-- My Atlas: the cities, towns and countries of all the reader's books (a
-- mixin on Whereabouts). Device-only (KOReader UI modules).
--
-- A book's places go in when it is closed after its map was used, or for the first
-- time, and when the collection is opened: only those up to the furthest page read, whatever Spoiler
-- Guard says. Kept in a file of its own on the device; nothing is sent.
local DataStorage = require("datastorage")
local DocSettings = require("docsettings")
local InfoMessage = require("ui/widget/infomessage")
local LuaSettings = require("luasettings")
local UIManager = require("ui/uimanager")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local util = require("util")
local T = require("ffi/util").template
local _ = require("gettext")
local N_ = _.ngettext

local bookdata = require("whereabouts/bookdata")
local bookstore = require("whereabouts/bookstore")
local collection = require("whereabouts/collection")
local listing = require("whereabouts/listing")
local scanfile = require("whereabouts/scanfile")
local symbols = require("whereabouts/symbols")
local syncbox = require("whereabouts/syncbox")
local viewmodel = require("whereabouts/viewmodel")

local FILE = "/whereabouts_places.lua"
local HEADINGS = { country = _("Countries"), capital = _("Capitals"), city = _("Cities"), town = _("Towns") }

local FINISHED = 0.99 -- how much of a book is read when all of it counts as read
local END = 1e9 -- further than any chapter goes
local checked = {} -- the files of old scans looked at since KOReader started

local M = {}

local function open_file()
    local file = LuaSettings:open(DataStorage:getSettingsDir() .. FILE)
    local books = file:readSetting("books")
    return file, type(books) == "table" and books or {}
end

local function has_quotes(book)
    for _key, p in pairs(book.places or {}) do
        if p.quote then return true end
    end
    return false
end

function M.install(Whereabouts)

    function Whereabouts:collectedBooks()
        local _file, books = open_file()
        return books
    end

    function Whereabouts:saveCollected(books)
        local file = open_file()
        file:saveSetting("books", books)
        file:flush()
    end

    -- Puts the places of a book in books, up to pos. D: its data; title; n: its number
    -- of chapters. Returns whether anything changed.
    function Whereabouts:putPlaces(books, id, title, D, pos, n)
        local at = { pos = pos, guard = true, chapters = n, on_map = true } -- not the places the reader hid
        local pins, ids = viewmodel.book_map(D, at), {}
        for _i, pin in ipairs(pins) do
            if type(pin.place.id) == "number" then ids[#ids + 1] = pin.place.id end
        end
        local rows = self.gaz:details(ids)
        -- The longest line that names each place, of those already read.
        local quotes = {}
        for _i, m in ipairs(viewmodel.visible(D, at)) do
            local q = m.quote
            if type(q) == "string" and #q > #(quotes[m.key] or "")
                and not bookdata.before(pos, { ch = m.ch, off = m.quote_off or m.off }) then quotes[m.key] = q end
        end
        for _i, pin in ipairs(pins) do pin.quote = quotes[pin.place.key] end
        -- Capitals of today, not of the book's time: one place, one symbol.
        for _i, pin in ipairs(pins) do pin.symbol = symbols.of(pin.place, rows[pin.place.id], nil, pin.label) end
        local before = books[id] and syncbox.write(books[id])
        collection.put(books, id, { title = title, chapters = n, pos = { ch = pos.ch, off = pos.off } }, pins)
        return before ~= syncbox.write(books[id])
    end

    -- Puts the open book's places in the collection.
    function Whereabouts:collectPlaces()
        local D = self:getBook()
        if not D.mentions[1] or not self:getPack(true) then return end
        local pos, known = self:currentPos()
        local n = known and self:chapters():count()
        -- Another chapter list than the scan's: which places were reached is not known.
        if not known or bookdata.list_changed(D, "ai", n) then return end
        local file, books = open_file()
        local ui = self.ui
        local id = self:bookId() or ui.document.file
        local old = books[id]
        if old and old.chapters == n then pos = collection.furthest(old.pos, pos) end
        local props = ui.doc_props or {}
        local title = props.display_title or props.title or ui.document.file:match("([^/]+)$")
        if not self:putPlaces(books, id, title, D, pos, n) then return end
        file:saveSetting("books", books)
        file:flush()
        self:syncPlacesChanged(id)
    end

    -- Books scanned before there was an atlas, or not opened since. They stay closed: how
    -- far one was read is known when it was finished, or is in the atlas already. The
    -- others come in when they are opened.

    -- The files of such books that were not looked at yet.
    function Whereabouts:oldScans()
        local out, seen = {}, self.settings:readSetting("atlas_seen") or {}
        local open = self.ui.document and self.ui.document.file
        for _i, item in ipairs(require("readhistory").hist) do
            local file = item.file
            if file ~= open and not seen[file] and not checked[file] then
                local dir = scanfile.find(file)
                for _j, name in ipairs(dir and { "/whereabouts.lua", "/historymap.lua" } or {}) do
                    if lfs.attributes(dir .. name, "mode") == "file" then
                        out[#out + 1] = { file = file, scan = dir .. name }
                        break
                    end
                end
            end
        end
        return out
    end

    function Whereabouts:addOldScan(item)
        checked[item.file] = true -- until KOReader starts again; a finished one: for good
        local sidecar = DocSettings:findSidecarFile(item.file)
        if not sidecar then return end
        local about = DocSettings.openSettingsFile(sidecar)
        local id = about:readSetting("partial_md5_checksum") or util.partialMD5(item.file) or item.file
        local file, books = open_file()
        local old = books[id]
        local finished = (about:readSetting("summary") or {}).status == "complete"
            or (about:readSetting("percent_finished") or 0) >= FINISHED
        -- One in the atlas already may have come without its quotes.
        if not finished and (not old or has_quotes(old)) then return end
        local D, problem, _settings, damaged = bookstore.open(item.scan)
        local n = type(D.ai) == "table" and D.ai.chapters
        if problem or damaged or not n or not D.mentions[1] then return end
        if not finished and old.chapters ~= n or not self:getPack(true) then return end
        self:repairBook(D) -- not saved: that is done when the book is opened
        local props = about:readSetting("doc_props") or {}
        local title = old and old.title or props.display_title or props.title
        if not title or title == "" then title = item.file:match("([^/]+)%.[^.]*$") or item.file end
        if self:putPlaces(books, id, title, D, finished and { ch = n, off = END } or old.pos, n) then
            file:saveSetting("books", books)
            file:flush()
            self:syncPlacesChanged(id)
        end
        if not finished then return end
        local seen = self.settings:readSetting("atlas_seen") or {}
        seen[item.file] = true
        self.settings:saveSetting("atlas_seen", seen)
        self.settings:flush()
    end

    -- Whether the open book was scanned and is not in the atlas.
    function Whereabouts:missingFromAtlas()
        if not scanfile.find(self.ui.document.file) then return false end
        return self:collectedBooks()[self:bookId() or self.ui.document.file] == nil
    end

    function Whereabouts:addOldScans(list, i)
        local item = list[i]
        if not item then return end
        local ok, err = pcall(self.addOldScan, self, item)
        if not ok then logger.warn("Whereabouts: an old scan did not come in:", err) end
    end

    -- A while after a book opens, one at a time, so that reading goes on.
    function Whereabouts:oldScansSoon()
        local list, i = nil, 0
        local function step()
            if not self.ui.document then return end
            if not list then
                local ok, found = pcall(self.oldScans, self)
                list = ok and found or {}
            end
            i = i + 1
            self:addOldScans(list, i)
            if list[i + 1] then UIManager:scheduleIn(1, step) end
        end
        UIManager:scheduleIn(5, step)
    end

    -- All that are left, at once: the reader opens the atlas.
    function Whereabouts:oldScansNow()
        local ok, list = pcall(self.oldScans, self)
        if not ok or not list[1] then return end
        local wait = InfoMessage:new{ text = _("Adding the books you scanned before…") }
        UIManager:show(wait)
        UIManager:forceRePaint()
        for i = 1, #list do self:addOldScans(list, i) end
        UIManager:close(wait)
    end

    -- Whether My Atlas shows places of this kind (one of listing.KINDS): yes, until turned off.
    function Whereabouts:atlasShows(kind)
        return not (self.settings:readSetting("atlas_hidden") or {})[kind]
    end

    -- Whether Atlas Settings leave anything out.
    function Whereabouts:atlasNarrowed()
        return self:atlasFinished() or next(self.settings:readSetting("atlas_hidden") or {}) ~= nil
    end

    -- The pins of the atlas, with the open book's places, and how many books they are from.
    function Whereabouts:atlasPins()
        local ok, err = pcall(self.collectPlaces, self)
        if not ok then logger.warn("Whereabouts: places not collected:", err) end
        local books = self:atlasBooks()
        local pins, from, n = {}, {}, 0
        for _i, pin in ipairs(collection.pins(books)) do
            if pin.place.lat and pin.place.lon and self:atlasShows(pin.symbol) then
                pins[#pins + 1] = pin
                for _j, b in ipairs(pin.books) do
                    if not from[b.id] then from[b.id], n = true, n + 1 end
                end
            end
        end
        return pins, n
    end

    function Whereabouts:atlasSize(places, books)
        return T(_("%1 from %2"), T(N_("%1 place", "%1 places", places), places), T(N_("%1 book", "%1 books", books), books))
    end

    -- The world map with the places of all the reader's books.
    function Whereabouts:openCollection()
        if not self:getPack() then return end
        self:oldScansNow()
        local ok, err = pcall(self.findBooks, self)
        if not ok then logger.warn("Whereabouts: books not looked for:", err) end
        local pins, n = self:atlasPins()
        if #pins == 0 then
            UIManager:show(InfoMessage:new{
                text = self:atlasNarrowed() and next(self:collectedBooks())
                    and _("There is nothing to show with what you chose in Settings > Atlas Settings.")
                    or next(self:collectedBooks()) and not next(self:atlasBooks())
                    and _("None of the books in your atlas is on this device.")
                    or _("Your atlas is empty. The cities, towns and countries that Gemini finds in your books come here as you read them. Places found by Scan Offline do not."),
            })
            return
        end
        local widget
        widget = self:showMap(pins, nil, nil, _("My Atlas"), {
            view = { kind = "atlas" },
            on_list = function() self:guarded("openCollectionList", pins) end,
            on_card = function(pin) self:showCollected(pin) end,
            on_shuffle = function() self:guarded("shufflePlaces", widget, pins) end,
        })
        if widget then
            widget:say({ text = self:atlasSize(#pins, n) })
        end
    end

    -- Goes to one of the places, close up, with a line of a book that names it. In no order,
    -- but every one comes once before any comes again.
    function Whereabouts:shufflePlaces(widget, pins)
        local left = widget.to_come
        if not left or #left == 0 then
            left = {}
            for i, pin in ipairs(pins) do left[i] = pin end
            widget.to_come = left
        end
        local i = math.random(#left)
        -- Not the one on the screen again, when all have been.
        if left[i] == widget.shown and #left > 1 then i = i % #left + 1 end
        local pin = table.remove(left, i)
        widget.shown = pin
        widget:say(nil)
        widget:goTo(pin.place, pin.symbol, self:atlasCaption(pin, true))
    end

    -- A place of the atlas: where it is, and the books it is in.
    function Whereabouts:showCollected(pin)
        local lines = {}
        for i, b in ipairs(pin.books) do lines[i] = T(_("%1: %2"), b.title or "?", b.n) end
        local country = pin.symbol ~= "country" and pin.place.country_name
        UIManager:show(InfoMessage:new{ text = pin.label .. (country and country ~= "" and ", " .. country or "") .. "\n"
            .. (pin.count == 1 and _("Mentioned once") or T(N_("Mentioned %1 time", "Mentioned %1 times", pin.count), pin.count)) .. "\n\n" .. table.concat(lines, "\n") })
    end

    -- The same places as a list, over the map: all, or one kind of them. A tap goes to the
    -- place on the map.
    function Whereabouts:openCollectionList(pins)
        local fold = self.pack.fold.fold
        local list
        -- Capitals are cities or towns too, by their size.
        local ids = {}
        for _i, pin in ipairs(pins) do
            if pin.symbol == "capital" then ids[#ids + 1] = tonumber(pin.place.key:match("^g(%d+)$")) end
        end
        local details = self.gaz:details(ids)
        for _i, pin in ipairs(pins) do
            local row = pin.symbol == "capital" and details[tonumber(pin.place.key:match("^g(%d+)$"))]
            pin.size = row and symbols.of({ name = pin.place.name, kind = "town" }, row, {}) == "town" and "town" or nil
        end
        -- What the list shows of them, by its order and the reader's choice of kind.
        local fields
        local kinds = {}
        for _i, kind in ipairs(listing.KINDS) do if self:atlasShows(kind) then kinds[#kinds + 1] = kind end end
        if self.atlas_kind and not self:atlasShows(self.atlas_kind) then self.atlas_kind = nil end
        function fields(by_kind)
            local rows, n = listing.atlas(pins, fold, by_kind, self.atlas_kind)
            local scopes = {}
            for i, kind in ipairs({ false, unpack(kinds) }) do
                scopes[i] = { text = kind and HEADINGS[kind] or _("All"), current = (self.atlas_kind or false) == kind,
                    callback = function()
                        self.atlas_kind = kind or nil
                        list:update(fields(list.by_kind))
                    end }
            end
            return { rows = rows, by_kind = by_kind, scopes = scopes, page = 1,
                title = T(N_("My Atlas: %1 Place", "My Atlas: %1 Places", n), n) }
        end
        local first = fields(true)
        list = require("whereabouts/placelist"):new{
            title = first.title,
            rows = first.rows,
            by_kind = true,
            scopes = first.scopes,
            none = _("None yet."),
            no_story = true,
            heading = function(group) return HEADINGS[group] end,
            where = function(pin)
                local n = T(N_("%1 book", "%1 books", #pin.books), #pin.books)
                local country = pin.symbol ~= "country" and pin.place.country_name
                return country and country ~= "" and country .. " · " .. n or n
            end,
            on_tap = function(pin)
                UIManager:close(list)
                local view = self.view
                if view and view.kind == "atlas" and view.widget then view.widget:goTo(pin.place, pin.symbol) end
            end,
            on_hold = function(pin) self:showCollected(pin) end,
            on_kind = function(by_kind)
                list:update(fields(by_kind))
            end,
            on_page = function() end,
        }
        UIManager:show(list)
    end
end

return M
