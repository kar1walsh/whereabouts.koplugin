-- Coordinates: keeps the books' maps the same on the reader's devices (a mixin on
-- Whereabouts). Device-only (KOReader UI modules). See syncbox.lua for what is sent
-- and how it is locked, and plugin/sync-server for the other end.
--
-- Off until the reader gets Coordinates (a code) or enters those of another device.
-- Then a book's map is fetched when the book opens and sent soon after it changes, only
-- while the device is online already; what could not be sent waits for the next time.
-- Requests are moved on a little at a time (net.lua), so reading carries on. No failed
-- request is sent again by itself.
local ButtonDialog = require("ui/widget/buttondialog")
local ConfirmBox = require("ui/widget/confirmbox")
local DataStorage = require("datastorage")
local InfoMessage = require("ui/widget/infomessage")
local InputDialog = require("ui/widget/inputdialog")
local LuaSettings = require("luasettings")
local UIManager = require("ui/uimanager")
local time = require("ui/time")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local T = require("ffi/util").template
local _ = require("gettext")
local N_ = _.ngettext

local bookdata = require("whereabouts/bookdata")
local bookmap = require("whereabouts/bookmap")
local collection = require("whereabouts/collection")
local syncbox = require("whereabouts/syncbox")
local viewmodel = require("whereabouts/viewmodel")

-- The server's address; nil: Coordinates is not offered.
local M = { URL = "https://whereabouts-sync.kar1walshkindle.workers.dev", POLL = 0.2, WAIT = 30, TURN = 100, BETWEEN = "between" }

local FILE = "/whereabouts_sync.lua"
local HELLO, PLACES = "hello", "places"
-- deps for a box locked or opened inside a job. A big one takes a Kindle a second or more:
-- it is done a little at a time, so that pages still turn.
local function in_turns(deps)
    local since = time.now()
    return setmetatable({ rest = function()
        if time.to_ms(time.now() - since) < M.TURN then return end
        coroutine.yield()
        since = time.now()
    end }, { __index = deps })
end

local NO_ANSWER = _("Your other devices' maps couldn't be reached. Check that Wi-Fi is on, then try again.")

local function info(text, seconds) UIManager:show(InfoMessage:new{ text = text, timeout = seconds }) end

-- Replaced by the specs.
function M.deps()
    local sha2 = require("ffi/sha2")
    local zlib = require("ffi/zlib")
    return {
        hmac = function(key, message) return sha2.hex2bin(sha2.hmac(sha2.sha256, key, message)) end,
        check = function(text) return sha2.md5(text):sub(1, 6) end,
        zip = zlib.zlib_compress,
        unzip = zlib.zlib_uncompress,
        random = function(n)
            local f = assert(io.open("/dev/urandom", "rb"))
            local s = f:read(n)
            f:close()
            assert(s and #s == n)
            return s
        end,
    }
end

function M.request(opts) return require("whereabouts/net").request(opts) end

function M.online()
    local ok, on = pcall(function() return require("ui/network/manager"):isConnected() end)
    return ok and on == true
end

-- The reader asked for something and Wi-Fi is off: KOReader turns it on, or asks to, and
-- then runs again. False when there is nothing to wait for.
local function connecting(again)
    if M.online() then return false end
    return (pcall(function() require("ui/network/manager"):runWhenConnected(again) end))
end

-- What is saved ------------------------------------------------------------------------

-- { code, keys, items = { [item] = { rev, dirty } } } of this device, or nil.
local saved
local function group()
    if not saved then
        local file = LuaSettings:open(DataStorage:getSettingsDir() .. FILE)
        saved = { file = file, data = file:readSetting("sync") }
        if type(saved.data) ~= "table" or type(saved.data.keys) ~= "table" or type(saved.data.items) ~= "table" then saved.data = nil end
    end
    return saved.data
end

local function save(data)
    group()
    if data ~= nil then saved.data = data or nil end
    saved.file:saveSetting("sync", saved.data)
    saved.file:flush()
end

function M.forget_cache() saved = nil end

-- One thing at a time ------------------------------------------------------------------

local jobs, running = {}, false

local function step()
    local job = jobs[1]
    if not job then running = false return end
    local ok, said = coroutine.resume(job.co)
    if not ok then
        logger.warn("Whereabouts: Coordinates failed:", said)
        if job.failed then job.failed() end
    end
    if coroutine.status(job.co) == "dead" then table.remove(jobs, 1)
    -- A long one lets the others go first where nothing of it is half done.
    elseif said == M.BETWEEN and jobs[2] then
        table.remove(jobs, 1)
        jobs[#jobs + 1] = job
    end
    if jobs[1] then UIManager:scheduleIn(jobs[1].poll and jobs[1].poll() or M.POLL, step) else running = false end
end

-- failed: called when fn ends with an error. poll(): the seconds until it goes on.
local function run(fn, failed, poll)
    jobs[#jobs + 1] = { co = coroutine.create(fn), failed = failed, poll = poll }
    if not running then
        running = true
        UIManager:scheduleIn(M.POLL, step)
    end
end

local MAX_BOX = 1024 * 1024 -- the most the server takes for one item (worker.js)

-- One request, from inside a job. Returns the status (nil: no answer), rev and body.
local function ask(keys, method, path, rev, body)
    local req = M.request{
        url = M.URL .. path, method = method, body = body,
        headers = { { "Authorization", "Bearer " .. syncbox.hex(keys.group) }, { "X-Rev", tostring(rev or 0) },
            { "Content-Type", "application/octet-stream" } },
        seconds = 60, connect_seconds = 20,
    }
    local r = req:step()
    while not r do
        coroutine.yield()
        r = req:step()
    end
    if r.error or not r.status or r.status >= 500 or r.status == 401 then
        logger.warn("Whereabouts: Coordinates: no answer:", r.error or r.status)
        return nil
    end
    return r.status, tonumber((r.headers or {})["x-rev"]) or 0, r.body
end

-- What tells a box from every other: its last bytes, which are made from all of it.
local function seal(box) return syncbox.hex(box:sub(-32)) end

-- Brings one item up to date. o: id; mine() -> what to send, or nil when there is
-- nothing; take(theirs, rev): puts in what came, returns what to send back, if
-- anything; later: the caller saves. Returns "sent", "same", "came", "none", "large" (the
-- server takes none of that size) or nil (no answer, or not understood).
-- o.fresh: what is there is asked for even when it is what this device had last.
local function exchange(C, o, deps)
    local item = syncbox.item(C.keys, o.id, deps)
    local result
    for i = 1, 2 do
        local rec = C.items[item] or { rev = 0, dirty = true }
        C.items[item] = rec
        local fresh = i == 1 and o.fresh
        local status, rev, box = ask(C.keys, "GET", "/v1/item/" .. item, fresh and 0 or rec.rev)
        if not status then return nil end
        local send, base = nil, rec.rev
        if status == 200 and rec.sent and type(box) == "string" and seal(box) == rec.sent then
            -- What this device sent last: it arrived, but the answer was lost.
            rec.rev, base, rec.sent = rev, rev, nil
        elseif status == 200 and (fresh or rev ~= rec.rev) then
            local theirs = syncbox.open(C.keys, item, box, in_turns(deps))
            if not theirs then
                logger.warn("Whereabouts: Coordinates: what came could not be opened")
                return nil
            end
            send = o.take(theirs, rev, rec)
            result, base = "came", rev
            if send == nil then break end
        elseif status == 404 then
            -- New there, or erased since.
            if rec.rev ~= 0 then rec.dirty = true end
            rec.rev, base = 0, 0
        elseif status ~= 200 then return nil end
        if send == nil then
            if not rec.dirty then result = result or "same" break end
            send = o.mine()
            if send == nil then result = "none" break end
        end
        local changes = rec.changes
        rec.dirty = true -- until the server has it
        local made
        local locked = syncbox.lock(C.keys, item, send, in_turns(deps))
        if #locked > MAX_BOX then result = "large" break end
        rec.sent = seal(locked)
        if group() == C then save() end -- KOReader may be closed before the answer comes
        status, made = ask(C.keys, "POST", "/v1/item/" .. item, base, locked)
        if status == 200 then
            rec.rev, result, rec.sent = made, result or "sent", nil
            -- Changed again while it was on its way: still to be sent.
            if rec.changes == changes then rec.dirty, rec.mine = nil, nil end
            break
        elseif status == 413 then result = "large" break
        elseif status ~= 409 then return nil end
    end
    if group() == C and not o.later then save() end
    return result
end

-- A book ----------------------------------------------------------------------------------

local function has_content(D)
    if D.mentions and D.mentions[1] or next(D.places or {}) or next(D.maps or {}) then return true end
    if type(D.ai) == "table" and next(D.ai.done or {}) then return true end
    for _k, t in pairs(D.edits or {}) do if type(t) == "table" and next(t) then return true end end
    return false
end

-- A map can change without this plugin: a scan is copied on over a cable, or the book is
-- deleted and put back. So of a map that is the same as on the other devices its file and
-- a check of what it says are kept (rec.file, rec.sum).
local function stamp(path)
    local a = path and lfs.attributes(path)
    return a and a.mode == "file" and a.size .. " " .. a.modification or nil
end

local function sum(D, deps)
    local s = syncbox.gist(D)
    if deps.rest then deps.rest() end
    return #s .. " " .. deps.check(s)
end

-- D: the map that is now the same everywhere, in the file at path.
local function in_step(rec, path, D, deps)
    if rec.dirty or rec.rev == 0 then return end
    rec.sum = sum(D, deps)
    rec.file = stamp(path)
end

-- Before an exchange: marks a map that was changed that way as one to be sent. book(): its
-- data. True when what the others have must be looked at: there is no map here any more, or
-- it was last the same before the check was kept.
local function look(rec, path, book, deps)
    if rec.rev == 0 then return false end
    local at = stamp(path)
    if not rec.dirty and at and at == rec.file then return false end
    local D = book()
    if not D then return false end
    -- Also when it was opened, and saved with nothing in it, before the map could come back.
    if not has_content(D) then return true end
    if rec.dirty then return false end
    if not rec.sum then return true end
    if sum(D, deps) == rec.sum then rec.file = at else rec.dirty = true end
    return false
end

-- What a book's map has, for choosing between two: whether Gemini has scanned the book
-- ("Pinned") and how many places it shows. An offline scan's places are not shown, so not
-- counted, where Gemini has scanned the chapter.
local function describe(D)
    D = bookdata.migrate(D)
    local done, all = bookdata.ai_done(D), (D.ai or {}).chapters
    local by = done == 0 and _("Unpinned")
        or all and done < all and T(_("Pinned, %1 of %2 chapters"), done, all) or _("Pinned")
    local n = #viewmodel.book_map(D, { guard = false, offline = true, on_map = true })
    return by .. ", " .. T(N_("%1 place", "%1 places", n), n)
end

-- For ui_syncall.lua.
M.inner = { describe = describe, look = look, in_step = in_step, sum = sum, group = group, save = save, run = run, exchange = exchange, has_content = has_content, in_turns = in_turns,
    connecting = connecting, info = info, NO_ANSWER = NO_ANSWER }

function M.install(Whereabouts)

    function Whereabouts:syncOn() return M.URL ~= nil and group() ~= nil end

    -- The open book's name for the collection and Coordinates: from what is in the file,
    -- so it is the same on every device that has the same file.
    function Whereabouts:bookId()
        local ui = self.ui
        local id = ui.doc_settings and ui.doc_settings:readSetting("partial_md5_checksum")
        if not id then
            local ok, sum = pcall(function() return require("util").partialMD5(ui.document.file) end)
            id = ok and sum or nil
        end
        return id
    end

    local function record(self, C)
        self.sync_item = self.sync_item or (self:bookId() and syncbox.item(C.keys, self:bookId(), M.deps()))
        local item = self.sync_item
        if not item then return nil end
        C.items[item] = C.items[item] or { rev = 0 }
        return C.items[item]
    end

    -- The open book went back to an older copy of its map: that never takes the place of
    -- the other devices' map without asking.
    function Whereabouts:syncStartsOver()
        if not self:syncOn() or not self:bookId() then return end
        local C = group()
        local rec = record(self, C)
        C.items[self.sync_item] = { rev = 0, dirty = true, changes = rec.changes }
        save()
    end

    -- The book was opened. With nothing on its map, one that was in step had its scan deleted
    -- here: this device has nothing of it any more. What is made now is new, and never takes
    -- the place of the other devices' map without asking.
    function Whereabouts:syncStartsEmpty()
        if has_content(self.book) or not self:syncOn() or not self:bookId() then return end
        local C = group()
        self.sync_item = self.sync_item or syncbox.item(C.keys, self:bookId(), M.deps())
        local rec = C.items[self.sync_item]
        if not rec or rec.rev == 0 then return end
        C.items[self.sync_item] = { rev = 0, changes = rec.changes }
        save()
    end

    -- The open book was saved with something changed.
    function Whereabouts:syncChanged()
        if self.sync_taking or not self:syncOn() then return end
        local C = group()
        local rec = record(self, C)
        if not rec then return end
        rec.changes = (rec.changes or 0) % 1000 + 1
        if not rec.dirty then
            rec.dirty = true
            save()
        end
        if self.sync_waits then return end
        self.sync_waits = true
        local function later()
            self.sync_waits = nil
            if not self.book then return end
            -- A scan saves as it goes: once at its end is enough.
            if self.ai then
                self.sync_waits = true
                return UIManager:scheduleIn(M.WAIT, later)
            end
            self:syncBook()
        end
        UIManager:scheduleIn(M.WAIT, later)
    end

    -- Puts theirs in the place of the open book's map. False when it can't be used.
    -- item: its record, from inside a job; then it is done a little at a time.
    function Whereabouts:syncTake(theirs, D, item)
        if self.book ~= D or not self.book_settings or self.ai then return false end
        local deps, changes = M.deps(), item and item.changes
        syncbox.unpack_book(theirs, function(ch) return self.ui.document and self:chapters():chapter_text(ch) end, deps.check,
            item and in_turns(deps).rest)
        -- The book was closed or changed, or a scan began, meanwhile: the next time.
        if item and (self.book ~= D or not self.book_settings or self.ai or item.changes ~= changes) then return false end
        local new, problem = bookdata.migrate(theirs)
        if problem or not new then return false end
        self:dropPicture()
        bookmap.skip = {}
        self.book, self.book_dirty, self.sync_taking = new, true, true
        local ok, err = pcall(self.saveBook, self)
        self.sync_taking = nil
        if not ok then error(err) end
        if self.view and self.view.kind == "book" then self:reopenMap() end
        self:refreshList()
        return true
    end

    -- What 2.6.0 left undone about the passages of a book, once: some did not come back when
    -- the map came from another device, and of some it is not known where they end.
    function Whereabouts:settleQuotes()
        local D, settings = self:getBook(), self.book_settings
        local missing = syncbox.missing(D)
        if not settings or not D.mentions[1] or missing == 0 and settings:isTrue("quotes_settled") then return end
        run(function()
            local function same() return self.book == D and self.book_settings == settings and self.ui.document ~= nil end
            if not same() then return end
            local deps = M.deps()
            local rest = in_turns(deps).rest
            local function text(ch) return same() and self:chapters():chapter_text(ch) end
            syncbox.unpack_book(D, text, deps.check, rest)
            local noted = syncbox.note_ends(D, text, rest)
            if not same() or noted == 0 and syncbox.missing(D) == missing and settings:isTrue("quotes_settled") then return end
            settings:saveSetting("quotes_settled", true)
            -- Not a change of the map: nothing to send.
            self.book_dirty, self.sync_taking = true, true
            local ok, err = pcall(self.saveBook, self)
            self.sync_taking = nil
            if not ok then error(err) end
        end)
    end

    -- Brings the open book's map up to date. said: tell the reader how it went.
    -- closing: the book is about to close, so only what changed here is sent.
    -- after: called when this book is known to be up to date with the other devices.
    -- done(result): called at the end, with exchange's result, "asked" (the reader, which map
    -- to keep), "newer" or "later" (it could not come in now). Returns whether it will be.
    function Whereabouts:syncBook(said, closing, after, done)
        if not self:syncOn() then return end
        if not M.online() then
            if said then info(NO_ANSWER) end
            return
        end
        local D, id = self:getBook(), self:bookId()
        if not id or not self.book_settings then return end
        local C, deps = group(), M.deps()
        local rec = record(self, C)
        if closing and not rec.dirty then return end
        if rec.rev == 0 and has_content(D) then rec.dirty = true end
        local empty = not has_content(D)
        local wait = said and InfoMessage:new{ text = _("Syncing…") }
        if wait then UIManager:show(wait) end
        run(function()
            if group() ~= C then
                if wait then UIManager:close(wait) end
                if done then done() end
                return
            end
            local conflict, settled
            local path = self.book_settings and self.book_settings.file
            local slowly = in_turns(deps)
            local function mine()
                settled = D
                return has_content(D) and { v = bookdata.VERSION, D = syncbox.pack_book(D, deps.check) } or nil
            end
            local result = exchange(C, {
                id = id,
                later = true,
                fresh = self.book == D and look(rec, path, function() return D end, slowly),
                mine = mine,
                take = function(theirs, rev, item)
                    if type(theirs.D) ~= "table" or type(theirs.v) ~= "number" then return nil end
                    if theirs.v > bookdata.VERSION then conflict = "newer" return nil end
                    if self.book ~= D or self.ai then conflict = "later" return nil end
                    local ours = has_content(D) and syncbox.pack_book(D, deps.check)
                    if ours and syncbox.same(ours, theirs.D) then
                        item.rev, item.dirty, settled = rev, nil, D
                    elseif ours and not item.dirty and rev == item.rev then
                        -- They have what this device had.
                        if sum(theirs.D, slowly) ~= sum(D, slowly) then return mine() end
                        settled = D
                    elseif ours and item.dirty then
                        conflict = function() self:syncChoose(D, theirs.D, rev, item) end
                    elseif self:syncTake(theirs.D, D, item) then
                        item.rev, item.dirty = rev, nil
                        settled = self.book
                    else conflict = "later" end
                    return nil
                end,
            }, deps)
            if result and group() == C then
                if settled then in_step(rec, path, settled, slowly) end
                save()
            end
            if wait then UIManager:close(wait) end
            if done then done(result and (type(conflict) == "function" and "asked" or conflict or result)) end
            if type(conflict) == "function" then return conflict() end
            -- Not when the others have a map that is no longer here.
            if after and result and not conflict and (rec.rev == 0 or has_content(self:getBook())) then after() end
            if conflict == "newer" then
                if said then info(_("This book's map comes from a newer Whereabouts. Update it on this device first.")) end
            elseif conflict then -- it could not come in now, and does the next time
                if said then
                    info(self.ai and _("Your other device has a newer map of this book. It can't come in while a scan is running. Sync again when the scan is finished.")
                        or _("Your other device has a newer map of this book, but it can't be used here."))
                end
            elseif result == "came" then
                -- By itself, only a small line at the top, and only for a whole new map:
                -- nobody is stopped from reading for each change.
                local text = _("This book's map came from your other device.")
                if said then info(text, 3)
                elseif empty and self.book then UIManager:show(require("ui/widget/notification"):new{ text = text }) end
            elseif said then
                if result == nil then info(NO_ANSWER)
                elseif result == "large" then info(_("This book's map is too large to sync. It stays on this device."))
                else
                    info(result == "none" and _("Nothing to sync yet. Scan the book for places first.")
                        or result == "sent" and _("Synced. This book's map was sent.") or _("Synced. This book's map is up to date."), 3)
                end
            end
        end, done)
        return true
    end

    -- Changed on two devices since they last met: the reader says which one stays.
    function Whereabouts:syncChoose(D, theirs, rev, item)
        if self.book ~= D then return end
        -- Asked before and not answered yet: this is the newer question.
        if self.sync_dialog then UIManager:close(self.sync_dialog) end
        local dialog
        local function keep(text, fn)
            return { { text = text, callback = function()
                UIManager:close(dialog)
                if self.book == D then fn() end
            end } }
        end
        dialog = ButtonDialog:new{
            title = _("This book's map was changed on two devices. Which one do you want to keep?") .. "\n\n"
                .. T(_("This device: %1"), describe(D)) .. "\n" .. T(_("The other device: %1"), describe(theirs)),
            buttons = {
                keep(_("This Device"), function()
                    item.rev, item.dirty = rev, true
                    save()
                    self:syncBook()
                end),
                keep(_("The Other Device"), function()
                    if self:syncTake(theirs, D) then
                        item.rev, item.dirty, item.sum, item.file = rev, nil, nil, nil
                        save()
                    end
                end),
                { { text = _("Decide Later"), callback = function() UIManager:close(dialog) end } },
            },
        }
        self.sync_dialog = dialog
        UIManager:show(dialog)
    end

    -- My Atlas: every device ends up with all the books of both. From inside a job; as
    -- exchange returns.
    function Whereabouts:exchangePlaces(C, deps)
        local function shared()
            local out = {}
            for id, b in pairs(self:collectedBooks()) do if not id:find("/", 1, true) then out[id] = b end end
            return collection.without_quotes(out)
        end
        return exchange(C, {
            id = PLACES,
            mine = function() local b = shared() return next(b) and { v = 1, books = b } or nil end,
            take = function(theirs, rev, item)
                if type(theirs.books) ~= "table" or theirs.v ~= 1 then return nil end
                local ours = self:collectedBooks()
                if collection.merge(ours, theirs.books, item.mine or item.dirty) then self:saveCollected(ours) end
                item.rev = rev
                local all = shared()
                if syncbox.write(all) ~= syncbox.write(theirs.books) then return { v = 1, books = all } end
                item.dirty, item.mine = nil, nil
                return nil
            end,
        }, deps)
    end

    function Whereabouts:syncPlaces()
        if not self:syncOn() or not M.online() then return end
        local C, deps = group(), M.deps()
        run(function()
            if group() == C then self:exchangePlaces(C, deps) end
        end)
    end

    -- id: the book whose places changed.
    function Whereabouts:syncPlacesChanged(id)
        if not self:syncOn() then return end
        local C = group()
        local item = syncbox.item(C.keys, PLACES, M.deps())
        C.items[item] = C.items[item] or { rev = 0 }
        local rec = C.items[item]
        -- Which books: only when it is known of every change since the last time.
        if id and (rec.mine or not rec.dirty) then
            rec.mine = rec.mine or {}
            rec.mine[id] = true
        else rec.mine = nil end
        rec.dirty, rec.changes = true, (rec.changes or 0) % 1000 + 1
        save()
    end

    -- When -------------------------------------------------------------------------------

    function Whereabouts:syncMeet()
        if not self.ui.document then return end
        local function auto() self:guarded("autoScan", 5) end
        if not self:syncOn() then return auto() end
        -- Another device may have scanned the book already.
        self:guarded("syncBook", false, false, auto)
        self:guarded("syncPlaces")
    end

    function Whereabouts:onReaderReady()
        if M.on_open then M.on_open(self) end
        self:guarded("noteNewBook")
        self:oldScansSoon()
        UIManager:scheduleIn(2, function()
            if not self.ui.document then return end
            self:guarded("settleQuotes")
            self:syncMeet()
        end)
    end

    function Whereabouts:onNetworkConnected()
        self:syncMeet()
        if M.on_network then M.on_network() end
    end

    -- Menu -------------------------------------------------------------------------------

    local ABOUT = _("Coordinates are a code that keeps your books' maps the same on all your devices, so each book is scanned only once. My Atlas is shared too.\n\nWhat is sent: the places, your changes and your choice of maps, locked with your Coordinates, which only your devices have. The book's text and your Gemini key are never sent.\n\nIt works by itself whenever Wi-Fi is already on: when you open or close a book, and soon after you change its map. Sync Coordinates does it at once, and Sync All Books does it for every book on this device. The book must be the same file on each device.")

    local NOW = _("Sends what changed here and brings what changed on your other devices: this book's map and My Atlas.")

    -- Both ways at once: the reader asks for it.
    function Whereabouts:syncNow()
        if connecting(function() self:syncNow() end) then return end
        self:guarded("syncBook", true)
        self:guarded("syncPlaces")
    end

    function Whereabouts:syncMenu()
        if not self:syncOn() then
            return {
                { text = _("Get Coordinates"), help_text = ABOUT, keep_menu_open = true, callback = function(menu) self:guarded("syncStart", menu) end },
                { text = _("Enter Coordinates"), help_text = ABOUT, keep_menu_open = true, callback = function(menu) self:guarded("syncJoin", menu) end },
            }
        end
        return {
            { text = _("Show My Coordinates"), help_text = ABOUT, keep_menu_open = true, callback = function() self:syncShowCode() end },
            { text = _("Sync Coordinates"), help_text = NOW, callback = function() self:syncNow() end },
            self:syncAllItem(),
            { text = _("Remove Coordinates"), keep_menu_open = true, callback = function(menu) self:guarded("syncLeave", menu) end },
        }
    end

    function Whereabouts:syncShowCode()
        info(T(_("Your Coordinates:\n\n%1\n\nOn your other device, choose Whereabouts → Settings → Coordinates → Enter Coordinates and type them in. Anyone who has them can see and change your maps, so keep them to yourself."),
            syncbox.show_code(group().code)))
    end

    -- code: the reader's (join), or a new one.
    function Whereabouts:syncSetUp(code, join, menu)
        if connecting(function() self:syncSetUp(code, join, menu) end) then return end
        if not M.online() then return info(NO_ANSWER) end
        local wait = InfoMessage:new{ text = _("Just a moment…") }
        UIManager:show(wait)
        run(function()
            local deps = M.deps()
            local keys = syncbox.keys(code, deps)
            local item = syncbox.item(keys, HELLO, deps)
            local status, _rev, box
            if join then status, _rev, box = ask(keys, "GET", "/v1/item/" .. item, 0)
            else status = ask(keys, "POST", "/v1/item/" .. item, 0, syncbox.lock(keys, item, { v = 1 }, deps)) end
            UIManager:close(wait)
            if status == 404 then return info(_("No device uses these Coordinates. Check them on your other device.")) end
            if status ~= 200 or join and not syncbox.open(keys, item, box, deps) then return info(NO_ANSWER) end
            self.sync_item = nil
            save({ code = code, keys = keys, items = {} })
            if menu and menu.updateItems then menu.item_table = self:syncMenu() menu:updateItems() end
            if join then info(_("Your devices are now in sync. Open a book you scanned on your other device, and its map arrives by itself."))
            else self:syncShowCode() end
            self:syncMeet()
        end)
    end

    function Whereabouts:syncStart(menu)
        UIManager:show(ConfirmBox:new{
            text = ABOUT, ok_text = _("Get Coordinates"),
            ok_callback = function() self:guarded("syncSetUp", syncbox.new_code(M.deps().random), false, menu) end,
        })
    end

    function Whereabouts:syncJoin(menu)
        local dialog
        dialog = InputDialog:new{
            title = _("Enter Coordinates"),
            description = _("Type the 12 letters and numbers your other device shows. Dashes don't matter."),
            input = "",
            buttons = { {
                { text = _("Cancel"), id = "close", callback = function() UIManager:close(dialog) end },
                { text = _("Sync"), is_enter_default = true, callback = function()
                    local code = syncbox.clean_code(dialog:getInputText())
                    if not code then return info(_("Those aren't Coordinates. They have 12 letters and numbers, and never I, L, O, 0 or 1.")) end
                    UIManager:close(dialog)
                    self:guarded("syncSetUp", code, true, menu)
                end },
            } },
        }
        UIManager:show(dialog)
        dialog:onShowKeyboard()
    end

    function Whereabouts:syncLeave(menu)
        local dialog
        local function left(text)
            save(false)
            self.sync_item = nil
            if menu and menu.updateItems then menu.item_table = self:syncMenu() menu:updateItems() end
            info(text)
        end
        dialog = ButtonDialog:new{
            title = _("Remove your Coordinates from this device? It stops syncing. The maps on it stay as they are."),
            buttons = {
                { { text = _("Remove"), callback = function()
                    UIManager:close(dialog)
                    left(_("Coordinates removed. This device no longer syncs."))
                end } },
                { { text = _("Remove and Erase What's Online"), callback = function()
                    UIManager:close(dialog)
                    if not M.online() then return info(NO_ANSWER) end
                    local C = group()
                    run(function()
                        if ask(C.keys, "POST", "/v1/erase", 0, "x") ~= 200 then return info(NO_ANSWER) end
                        left(_("Nothing of yours is online any more, and this device no longer syncs. Remove the Coordinates from your other devices too, or they will send their maps again."))
                    end)
                end } },
                { { text = _("Cancel"), callback = function() UIManager:close(dialog) end } },
            },
        }
        UIManager:show(dialog)
    end
end

return M
