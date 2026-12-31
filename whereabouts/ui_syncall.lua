-- Sync All Books: brings the map of every book on this device, and My Atlas, up to date
-- with the reader's other devices (see ui_sync.lua), one after the other. Device-only
-- (KOReader UI modules).
--
-- Only when the reader asks for it, from the home screen or in a book. It then runs in the
-- background, whatever book is opened or closed, and says how it went at the end. Without
-- Wi-Fi it waits until there is some. The open book is left to its own Whereabouts, which
-- has its map in memory: nothing is written over that. A map changed on two devices is left
-- for when its book is opened: then the reader is asked which one to keep. A book that was
-- never opened here stays so: only its map is put beside it.
local ButtonDialog = require("ui/widget/buttondialog")
local DocSettings = require("docsettings")
local Notification = require("ui/widget/notification")
local UIManager = require("ui/uimanager")
local lfs = require("libs/libkoreader-lfs")
local util = require("util")
local T = require("ffi/util").template
local _ = require("gettext")
local N_ = _.ngettext

local bookdata = require("whereabouts/bookdata")
local bookstore = require("whereabouts/bookstore")
local carry_over = require("whereabouts/carry_over")
local scanfile = require("whereabouts/scanfile")
local sync = require("whereabouts/ui_sync")
local syncbox = require("whereabouts/syncbox")

local inner = sync.inner
local SAVED_FILE, OLD_SAVED_FILE = "/whereabouts.lua", "/historymap.lua" -- as in main.lua
local POLL = 0.02 -- while nobody is reading
local NAMED = 5 -- books named at the end

local M = {}

local current -- the run there is, or nil: one for all of KOReader
local worker = {} -- what of Whereabouts it needs; not the open book's, which comes and goes

-- The open book's Whereabouts, or nil.
local function reader()
    local ok, ReaderUI = pcall(require, "apps/reader/readerui")
    local ui = ok and type(ReaderUI) == "table" and ReaderUI.instance
    return ui and ui.document and ui.whereabouts or nil
end

-- The saved map of a closed book: its data, a problem or nil, and what to save it through.
local function open_book(path)
    local dir = DocSettings:getSidecarDir(path)
    pcall(scanfile.bring, path, dir)
    local D, problem, settings, damaged = bookstore.open(carry_over.file(dir .. OLD_SAVED_FILE, dir .. SAVED_FILE))
    -- A damaged file is put right when the reader opens the book, who is told so.
    return D, problem or damaged and "unreadable" or nil, settings, dir
end

-- One closed book, from inside the job. Returns "came", "sent", "same", "none", "choose",
-- "newer", "large", "bad" (its file here can't be used), "opened" (meanwhile: nothing was changed) or
-- nil when there was no answer.
local function sync_book(C, book, run, deps)
    local item = syncbox.item(C.keys, book.id, deps)
    local known, how = C.items[item], nil
    local D, problem, settings, dir
    local function load()
        if not D then D, problem, settings, dir = open_book(book.path) end
        return D
    end
    -- Whether its map must not be read or written any more.
    local function hands_off()
        if run.touched[book.id] then how = "opened"
        elseif run ~= current or lfs.attributes(book.path, "mode") ~= "file" then how = "none"
        else return false end
        return true
    end
    if (not known or known.rev == 0) and scanfile.find(book.path) then
        load()
        if problem then return "bad" end
        if inner.has_content(D) then
            C.items[item] = known or { rev = 0 }
            C.items[item].dirty = true
        end
        deps.rest()
    end
    local dir_now = scanfile.find(book.path)
    local fresh = known and inner.look(known, dir_now and dir_now .. SAVED_FILE, load, deps)
    if problem then return "bad" end
    local function mine()
        if hands_off() then return nil end
        load()
        if problem then how = "bad" return nil end
        return inner.has_content(D) and { v = bookdata.VERSION, D = syncbox.pack_book(D, deps.check) } or nil
    end
    local result = inner.exchange(C, {
        id = book.id,
        later = true,
        fresh = fresh,
        mine = mine,
        take = function(theirs, rev, rec)
            if type(theirs.D) ~= "table" or type(theirs.v) ~= "number" then return nil end
            if theirs.v > bookdata.VERSION then how = "newer" return nil end
            if hands_off() then return nil end
            load()
            if problem then how = "bad" return nil end
            deps.rest()
            local ours = inner.has_content(D) and syncbox.pack_book(D, deps.check)
            local same = ours and syncbox.same(ours, theirs.D)
            deps.rest()
            local new, wrong
            if not same then
                new, wrong = bookdata.migrate(theirs.D)
                deps.rest()
            end
            -- From here on nothing comes in between.
            if hands_off() then return nil end
            if same then
                rec.rev, rec.dirty, how = rev, nil, "same"
                return nil
            elseif ours and not rec.dirty and rev == rec.rev then
                -- They have what this device had.
                how = inner.sum(theirs.D, deps) == inner.sum(D, deps) and "same" or "sent"
                return how == "sent" and mine() or nil
            elseif ours and rec.dirty then how = "choose" return nil end
            if wrong or not new then how = "bad" return nil end
            -- The passages come back from the book when it is opened (settleQuotes).
            util.makePath(dir)
            settings:saveSetting("data", new)
            settings:flush()
            rec.rev, rec.dirty, how = rev, nil, "came"
            D = new
            return nil
        end,
    }, deps)
    result = result and (how or result ~= "came" and result or "bad")
    local rec = C.items[item]
    -- Not when it was opened meanwhile: then D is no longer what the book has.
    if result and rec and D and not problem and inner.has_content(D) and not run.touched[book.id] then
        inner.in_step(rec, settings.file, D, deps)
    end
    -- Nothing here and nothing there: not to be noted for every book there is.
    if not known and rec and rec.rev == 0 and not rec.changes and how ~= "opened"
        and not (D and inner.has_content(D)) then C.items[item] = nil end
    return result
end

-- One book, open or not. As sync_book; also "own": the open book's Whereabouts sees to it.
local function one(C, book, run, deps)
    local wb = reader()
    if wb and (wb.ui.document.file == book.path or wb:bookId() == book.id) then
        -- It does so by itself soon after the book opens, and at the end of a scan.
        if run.touched[book.id] then return "opened" end
        if wb.ai then return "own" end
        local answer, over
        if not wb:syncBook(false, false, nil, function(result) answer, over = result, true end) then
            return sync.online() and "own" or nil
        end
        while not over do coroutine.yield(sync.BETWEEN) end
        return answer == "later" and "opened" or answer == "asked" and "own" or answer
    end
    run.touched[book.id] = nil
    return sync_book(C, book, run, deps)
end

-- How it went -------------------------------------------------------------------------

-- A line at the top while the reader reads and has nothing to do; else a message.
local function say(line, text)
    if line and reader() then UIManager:show(Notification:new{ text = line, timeout = 3 })
    else inner.info(text or line) end
end

local function report(run)
    local n = run.n
    if run.failed then return say(nil, _("Whereabouts hit an error. Details are in crash.log.")) end
    local came = n.came and T(N_("%1 map came in.", "%1 maps came in.", n.came), n.came)
    local sent = n.sent and T(N_("%1 map was sent.", "%1 maps were sent.", n.sent), n.sent)
    local out = {}
    if run.lost then out[1] = inner.NO_ANSWER
    elseif not (came or sent or n.choose or n.newer or n.large or n.bad) then return say(_("All your books are up to date."))
    else out[1] = _("Your books are synced.") end
    out[#out + 1] = came
    out[#out + 1] = sent
    if n.bad then out[#out + 1] = T(N_("%1 book couldn't be synced.", "%1 books couldn't be synced.", n.bad), n.bad) end
    if n.large then out[#out + 1] = T(N_("%1 map is too large to sync.", "%1 maps are too large to sync.", n.large), n.large) end
    if n.newer then out[#out + 1] = _("Some maps come from a newer Whereabouts. Update it on this device to get them.") end
    if n.choose then
        local names, books = {}, worker:collectedBooks()
        for i, book in ipairs(run.choose) do
            if i > NAMED then names[i] = T(_("and %1 more"), #run.choose - NAMED) break end
            -- Its title, when My Atlas has the book; else the name of its file.
            local title = (books[book.id] or {}).title
            names[i] = title and title ~= "" and title or (book.path:match("([^/]+)$"):gsub("%.[^.]*$", ""))
        end
        out[#out + 1] = N_("This map was changed on two devices. Open the book to choose which one to keep:",
            "These maps were changed on two devices. Open each book to choose which one to keep:", n.choose) .. "\n" .. table.concat(names, "\n")
    end
    local plain = not (run.lost or n.bad or n.large or n.newer or n.choose)
    say(plain and T(_("Books synced. %1"), table.concat({ came or sent, came and sent }, " ")), table.concat(out, "\n\n"))
end

local function close_dialog()
    if M.dialog then UIManager:close(M.dialog) end
    M.dialog = nil
end

local function finish(run, quiet)
    if run.done then return end
    run.done = true
    if current == run then current = nil end
    if not run.waiting then UIManager:allowStandby() end
    close_dialog()
    if not quiet then report(run) end
end

-- The work ----------------------------------------------------------------------------

local function go(run)
    local C = run.C
    local deps = inner.in_turns(sync.deps())
    local function over() return run ~= current or inner.group() ~= C end
    if not run.books then
        local books = worker:scannableBooks(deps.rest)
        -- The open one first: the reader is looking at it.
        local wb = reader()
        local id = wb and wb:bookId()
        for i, book in ipairs(books) do
            if book.id == id then table.insert(books, 1, table.remove(books, i)) break end
        end
        run.books, run.at = books, 0
    end
    -- without: how many in a row had no answer. My Atlas is first: when there is none for
    -- it, there is none for the others.
    local without, silent = 0, false
    if not over() and not run.atlas then
        run.atlas = worker:exchangePlaces(C, deps) ~= nil
        silent = not run.atlas
    end
    while not over() and not silent and run.at < #run.books do
        coroutine.yield(sync.BETWEEN) -- the open book's own sync goes first
        if over() then break end
        run.at = run.at + 1
        local book = run.books[run.at]
        local result = one(C, book, run, deps)
        if over() then break end
        if result == "came" or result == "sent" then inner.save() end
        if result == "opened" then
            -- Its own sync does it, unless it is closed again before that: once more at the end.
            if not book.again then
                book.again = true
                run.books[#run.books + 1] = book
            end
        elseif result == "choose" then run.choose[#run.choose + 1] = book end
        run.n[result or "bad"] = (run.n[result or "bad"] or 0) + 1
        without = result and 0 or without + 1
        silent = without > 1
    end
    if inner.group() == C then inner.save() end
    if over() then return finish(run, true) end
    if silent then
        -- Those without an answer are still to be done.
        run.at = run.at - without
        run.n.bad = (run.n.bad or 0) > without and run.n.bad - without or nil
        if not sync.online() then
            run.waiting = true
            UIManager:allowStandby()
            return
        end
        run.lost = true
    end
    finish(run)
end

local function work(run)
    UIManager:preventStandby()
    inner.run(function() go(run) end, function()
        run.failed = true
        finish(run)
    end, function() return reader() and sync.POLL or POLL end)
end

-- Wi-Fi is back.
function M.resume()
    local run = current
    if not run or not run.waiting or not sync.online() then return end
    run.waiting = nil
    work(run)
end
sync.on_network = M.resume

-- A book was opened: from now on its own Whereabouts has its map.
function sync.on_open(wb)
    local id = current and wb:bookId()
    if id then current.touched[id] = true end
end

-- On the screen ------------------------------------------------------------------------

local function menu_text()
    local run = current
    if not run then return _("Sync All Books") end
    if run.waiting then return _("Syncing All Books: Waiting for Wi-Fi") end
    if not run.books then return _("Syncing All Books…") end
    return T(_("Syncing All Books: %1 of %2"), run.at, #run.books)
end

local function show_progress()
    close_dialog()
    if not current then return end
    M.dialog = ButtonDialog:new{
        title = menu_text() .. "\n\n" .. (current.waiting and _("It carries on by itself when Wi-Fi is back.")
            or _("It runs in the background. You can keep reading, and open or close books.")),
        title_align = "left",
        buttons = { {
            { text = _("Stop Sync"), callback = function()
                local run = current
                if run then finish(run, true) end
                close_dialog()
                UIManager:show(Notification:new{ text = _("Sync stopped.") })
            end },
            { text = _("Refresh"), callback = function()
                M.resume()
                show_progress()
            end },
            { text = _("Close"), callback = close_dialog },
        } },
    }
    UIManager:show(M.dialog)
end

function M.install(Whereabouts)
    for _i, name in ipairs({ "exchangePlaces", "collectedBooks", "saveCollected", "booksHere", "scannableBooks" }) do
        worker[name] = Whereabouts[name]
    end

    -- Starts it, or shows how far it is.
    function Whereabouts:syncAll()
        if current then return show_progress() end
        if not self:syncOn() then
            return inner.info(reader() and _("This device has no Coordinates yet. Set them up under Whereabouts → Settings → Coordinates.")
                or _("This device has no Coordinates yet. Open a book, then set them up under Whereabouts → Settings → Coordinates."))
        end
        if inner.connecting(function() self:guarded("syncAll") end) then return end
        if not sync.online() then return inner.info(inner.NO_ANSWER) end
        current = { C = inner.group(), n = {}, choose = {}, touched = {} }
        UIManager:show(Notification:new{ text = _("Syncing all your books in the background.") })
        work(current)
    end

    function Whereabouts:onWhereaboutsSyncAll()
        self:guarded("syncAll")
        return true
    end

    function Whereabouts:syncAllItem()
        return {
            text_func = menu_text,
            help_text = _("Brings the maps of all the books on this device, and My Atlas, up to date with your other devices, in the background. You can keep reading, and open or close books. Nothing goes to Google, and the books' text is never sent."),
            keep_menu_open = true,
            callback = function(touchmenu)
                touchmenu:closeMenu()
                self:onWhereaboutsSyncAll()
            end,
        }
    end
end

return M
