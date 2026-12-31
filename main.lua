-- Whereabouts for KOReader: an offline world map of the places in the book.
-- This file wires the core modules in whereabouts/ into KOReader: the main
-- menu, gesture actions, the map, "Show on Map" in
-- the dictionary popup and the highlight dialog, and the About screen.
-- The place card, the settings and the scans live in the ui_* mixins installed at the end.
-- Device-only (KOReader UI modules); the specs only check that it parses.

local ButtonDialog = require("ui/widget/buttondialog")
local ConfirmBox = require("ui/widget/confirmbox")
local DataStorage = require("datastorage")
local Dispatcher = require("dispatcher")
local DocSettings = require("docsettings")
local InfoMessage = require("ui/widget/infomessage")
local LuaSettings = require("luasettings")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local logger = require("logger")
local util = require("util")
local T = require("ffi/util").template
local _ = require("gettext")

local bookdata = require("whereabouts/bookdata")
local bookmap = require("whereabouts/bookmap")
local bookstore = require("whereabouts/bookstore")
local carry_over = require("whereabouts/carry_over")
local chapters = require("whereabouts/chapters")
local gazetteer = require("whereabouts/gazetteer")
local map_download = require("whereabouts/map_download")
local ignorelist = require("whereabouts/ignorelist")
local matcher = require("whereabouts/matcher")
local pack = require("whereabouts/pack")
local rank = require("whereabouts/rank")
local scanfile = require("whereabouts/scanfile")
local tilesource = require("whereabouts/tilesource")
local symbols = require("whereabouts/symbols")
local viewmodel = require("whereabouts/viewmodel")

-- What is saved goes by these names, and went by OLD_* before 0.7.0.
local PACK_DIR, OLD_PACK_DIR = "/whereabouts_pack", "/historymap_pack"
local SAVED_FILE, OLD_SAVED_FILE = "/whereabouts.lua", "/historymap.lua" -- the settings, and each book's places
local LOOKUP_ZOOM = 6
local PICK_MAX = 8

local Whereabouts = WidgetContainer:extend{
    name = "whereabouts",
    is_doc_only = false, -- KOReader's home screen gets ui_home's instead: see the end
}

function Whereabouts:init()
    self.view = nil -- KOReader hands every plugin its own view; here it is the open map
    local dir = DataStorage:getSettingsDir()
    local file, carried = carry_over.file(dir .. OLD_SAVED_FILE, dir .. SAVED_FILE)
    self.settings = LuaSettings:open(file)
    if carried and not self.settings:readSetting("was_history_map") then
        self.settings:saveSetting("was_history_map", true)
        self.settings:flush()
    end
    self:onDispatcherRegisterActions()
    if self.ui and self.ui.menu then
        self.ui.menu:registerToMainMenu(self)
    end
    self:registerLookupButtons()
end

function Whereabouts:onDispatcherRegisterActions()
    -- These action IDs must never change: readers' saved gestures point at them.
    require("whereabouts/ui_home").actions()
    Dispatcher:registerAction("whereabouts_open", {
        category = "none",
        event = "WhereaboutsOpen",
        title = _("Whereabouts: Open Map"),
        reader = true,
    })
    Dispatcher:registerAction("whereabouts_list", {
        category = "none",
        event = "WhereaboutsList",
        title = _("Whereabouts: List of Places"),
        reader = true,
    })
    Dispatcher:registerAction("whereabouts_menu", {
        category = "none",
        event = "WhereaboutsMenu",
        title = _("Whereabouts: Open Menu"),
        reader = true,
    })
    Dispatcher:registerAction("whereabouts_guard", {
        category = "none",
        event = "WhereaboutsGuard",
        title = _("Whereabouts: Spoiler Guard On/Off"),
        reader = true,
    })
    if require("whereabouts/ui_sync").URL then
        Dispatcher:registerAction("whereabouts_sync", {
            category = "none",
            event = "WhereaboutsSync",
            title = _("Whereabouts: Sync Coordinates"),
            reader = true,
        })
    end
    -- Gestures set up before 0.7.0 point at these: kept only for readers who had it.
    if not self.settings:readSetting("was_history_map") then return end
    for id, event in pairs({ historymap_open = "WhereaboutsOpen", historymap_list = "WhereaboutsList",
        historymap_here_now = "WhereaboutsOpen", historymap_journey = "WhereaboutsOpen" }) do
        Dispatcher:registerAction(id, {
            category = "none",
            event = event,
            title = event == "WhereaboutsList" and _("Whereabouts: List of Places (old gesture)")
                or _("Whereabouts: Open Map (old gesture)"),
            reader = true,
        })
    end
end

-- A menu entry that closes the menu, then runs action.
local function entry(text, action)
    return {
        text = type(text) == "string" and text or nil,
        text_func = type(text) == "function" and text or nil,
        keep_menu_open = true,
        callback = function(touchmenu)
            touchmenu:closeMenu()
            action()
        end,
    }
end

function Whereabouts:addToMainMenu(menu_items)
    menu_items.whereabouts = {
        text = _("Whereabouts"),
        sorting_hint = "tools",
        -- Built when opened: what it says depends on the book.
        sub_item_table_func = function() return self:menuItems() end,
    }
end

function Whereabouts:menuItems()
    local function scan(kind)
        return entry(function() return self:scanMenuText(kind) end, function() self:scanMenuTap(kind) end)
    end
    return {
        entry(_("Open Map"), function() self:onWhereaboutsOpen() end),
        scan("book"),
        { text = _("More Scans"), sub_item_table = { scan("chapter"), scan("offline"), self:autoScanItem() } },
        {
            text = _("Spoiler Guard"),
            help_text = _("Hides places you haven't reached yet. On for fiction and off for history, until you change it for a book."),
            checked_func = function() return self:guardOn() end,
            callback = function() self:setGuard(not self:guardOn()) end,
        },
        {
            text = _("This Book"),
            sub_item_table = {
                entry(_("List of Places"), function() self:onWhereaboutsList() end),
                self:genreMenu(),
                entry(_("Book's Maps"), function() self:guarded("bookMapsDialog") end),
                { text = _("Where It's Set"), sub_item_table = self:kindMenu() },
            },
        },
        entry(_("My Atlas"), function() self:guarded("openCollection") end),
        { text = _("Settings"), sub_item_table = self:settingsMenu() },
        {
            text = _("About"),
            keep_menu_open = true,
            callback = function() self:showAbout() end,
        },
    }
end

function Whereabouts:registerLookupButtons()
    local dictionary = self.ui and self.ui.dictionary
    if dictionary and dictionary.addToDictButtons then
        dictionary:addToDictButtons{
            -- Readers' saved popup layouts know the button by its id.
            id = self.settings:readSetting("was_history_map") and "historymap_show" or "whereabouts_show",
            menu_text = _("Show on Map"),
            text = _("Show on Map"),
            -- Not in Wikipedia popups: the word there is an article title.
            show_func = function(dict_popup) return not dict_popup.is_wiki end,
            callback = function(dict_popup)
                local word = dict_popup.word
                dict_popup:onClose()
                if word then self:showOnMap(word) end
            end,
        }
    end
    local highlight = self.ui and self.ui.highlight
    if highlight and highlight.addToHighlightDialog then
        highlight:addToHighlightDialog("12_whereabouts_show", function(hl)
            return {
                text = _("Show on Map"),
                callback = function()
                    -- onClose clears the selection, so read the text first.
                    local text = hl.selected_text and hl.selected_text.text
                    hl:onClose()
                    if text then self:showOnMap(text) end
                end,
            }
        end)
    end
end

-- State ------------------------------------------------------------------------

local function info(text)
    UIManager:show(InfoMessage:new{ text = text })
end

local function is_single_token(norm)
    return not norm:find(" ", 1, true)
end

-- The spoiler guard is each book's own choice. Without one it is on for fiction and off
-- for history. A book of neither follows the setting earlier versions had for all books;
-- without that it is off.
function Whereabouts:guardOn()
    local own = self:getBook().guard
    if type(own) == "boolean" then return own end
    local genre = bookdata.genre(self:getBook())
    if genre then return genre == "fiction" end
    return self.settings:isTrue("spoiler_guard")
end

function Whereabouts:setGuard(on)
    self:getBook().guard = on
    self.book_dirty = true
    self:saveBook()
end

-- Runs self[method](self, ...) and, if it raises, logs the traceback and
-- tells the reader instead of crashing: a failing places.sqlite query (a
-- damaged pack) gets the incompatible-pack message, anything else a generic one.
function Whereabouts:guarded(method, ...)
    local n, args = select("#", ...), { ... }
    local err
    local ok = xpcall(function()
        return self[method](self, unpack(args, 1, n))
    end, function(e)
        err = e
        return debug.traceback(tostring(e), 2)
    end)
    if ok then return end
    logger.warn("Whereabouts:", method, "failed:", debug.traceback(tostring(err)))
    if gazetteer.is_db_error(err) then
        info(_(pack.MESSAGES.incompatible))
    else
        info(_("Whereabouts hit an error. Details are in crash.log."))
    end
end

-- A damaged places.sqlite only fails when queried: probe it once.
local function places_readable(P)
    return pcall(function()
        P.places_db:rows("SELECT 1 FROM names LIMIT 1")
        P.places_db:rows("SELECT id FROM places_v LIMIT 1")
    end)
end

-- Opens the map in dir: the pack, or nil, its problem ("missing" or
-- "incompatible") and for incompatible what is wrong, in plain words.
local function open_pack(dir)
    local current = map_download.CURRENT
    -- A file that was not copied whole may still open; its size tells.
    local short = pack.version(dir) == current.version and pack.wrong_size(dir, current.files)
    if short then return nil, "incompatible", short end
    local P, code, why = pack.open(dir)
    if P then
        local ok, err = places_readable(P)
        if not ok then
            P:close()
            return nil, "incompatible", "places.sqlite could not be read. (" .. tostring(err) .. ")"
        end
    end
    return P, code, why
end

function Whereabouts:packDir()
    local dir = DataStorage:getDataDir()
    local folder = carry_over.folder(dir .. OLD_PACK_DIR, dir .. PACK_DIR, "pack.lua")
    if not self.map_run and not pack.version(folder) then self:mapDownload().recover() end
    return folder
end

-- The open pack with its gazetteer, tile source and matcher, or nil (after
-- telling the reader why).
-- quiet: say nothing when there is no map (the sleep screen).
function Whereabouts:getPack(quiet)
    if self.pack then return self.pack end
    local dir = self:packDir()
    local P, code, why = open_pack(dir)
    if not P then
        local text = _(pack.MESSAGES[code])
        if why then
            logger.warn("Whereabouts: the map in", dir, "was refused:", why)
            -- The first sentence, in plain words; the rest (the library's own) is in crash.log.
            text = text .. "\n\n" .. why:gsub("%s*%(.*$", "") .. " " .. _("Details are in crash.log.")
        end
        if not quiet then self:mapMenuTap(text, code) end
        return nil
    end
    self.pack = P
    self.gaz = gazetteer.new(P)
    self.source = tilesource.new(P)
    local L = self:ignoreSets()
    self.ignore = L.ignore
    -- Given names: ignored for single-word page matches only (scans).
    self.given_names = L.given
    self.matcher = matcher.new(self:matcherOpts(P, self.gaz))
    self:repairBook()
    return P
end

-- Puts right what an earlier version's scan left out of this book (ai_apply.repair),
-- or of the data of another one.
function Whereabouts:repairBook(other)
    local D = other or self:getBook()
    if type(D.ai) ~= "table" or self.ai and not other then return end
    local ok, changed = pcall(function()
        return require("whereabouts/ai_apply").repair(D, {
            lookup = function(n) return self.gaz:lookup(n) end, fold = self.pack.fold.fold })
    end)
    if not ok then logger.warn("Whereabouts: book not repaired:", changed)
    elseif changed and not other then self.book_dirty = true end
end

-- The built-in ignore words and given names with the reader's additions and
-- un-ignores (global settings), as ignorelist.build returns them.
function Whereabouts:ignoreSets()
    return ignorelist.build(require("whereabouts/ignore_default"), require("whereabouts/names_default"),
        self.settings:readSetting("ignore_added"), self.settings:readSetting("ignore_unignored"))
end

-- Options for matcher.new over pack P and its gazetteer G. Shared by getPack
-- and the scan subprocess (which opens its own pack).
function Whereabouts:matcherOpts(P, G)
    return {
        fold = P.fold,
        lookup = function(n)
            if is_single_token(n) then return #(G:lookup_loose(n)) > 0 end
            return G:has(n)
        end,
        max_words = G:max_words(),
        ignore = self.ignore or self:ignoreSets().ignore,
        given = function(n) return (self.given_names or {})[n] == true end,
    }
end

-- Gazetteer rows for a norm: exact; loose variants ("river liffey") only for
-- a single word. Also returns true when the rows came from such a variant.
-- G: the gazetteer to ask (default self.gaz).
function Whereabouts:placesFor(norm, G)
    G = G or self.gaz
    local rows = G:lookup(norm)
    if #rows == 0 and is_single_token(norm) then
        local variant
        rows, variant = G:lookup_loose(norm)
        return rows, #rows > 0 and variant ~= norm
    end
    return rows, false
end

function Whereabouts:featuresFor(norm)
    return self.gaz:lookup_features(norm)
end

function Whereabouts:chapters()
    if not self.chap then self.chap = chapters.new(self.ui) end
    return self.chap
end

function Whereabouts:bookFile()
    local doc = self.ui and self.ui.document
    local dir = DocSettings:getSidecarDir(doc and doc.file or "")
    if dir == "" then return nil end
    return dir, dir .. SAVED_FILE
end

function Whereabouts:getBook()
    if self.book then return self.book end
    local dir, file = self:bookFile()
    if file then
        local found, err = pcall(scanfile.bring, self.ui.document.file, dir)
        if not found then logger.warn("Whereabouts: the scan was not looked for elsewhere:", err) end
        file = carry_over.file(dir .. OLD_SAVED_FILE, file)
        local D, problem, settings, damaged = bookstore.open(file)
        self.book = D
        if problem then
            self:bookProblem(file, problem)
        else
            self.book_settings = settings
            if damaged then self:guarded("bookRestored", file, damaged) end
            self:guarded("syncStartsEmpty")
        end
    else
        self.book = bookdata.new()
    end
    self.book_dirty = false
    return self.book
end

-- The saved file could not be used. self.book_settings stays nil, so nothing
-- is saved over it; the reader is told once, when the book opens.
function Whereabouts:bookProblem(file, problem)
    self.book_settings = nil
    local copy = bookstore.keep_copy(file)
    logger.warn("Whereabouts: cannot use", file, problem, "copy:", copy)
    local text = _("This book's saved places can't be read. They're left as they are, and new changes won't be saved.")
    if copy then text = text .. "\n\n" .. T(_("A copy is kept in %1"), copy) end
    UIManager:nextTick(function() info(text) end)
end

-- The saved file was damaged, and the book goes on from KOReader's backup of it.
function Whereabouts:bookRestored(file, copy)
    logger.warn("Whereabouts: damaged:", file, "copy:", copy)
    bookstore.restore(file, self.book_settings)
    self:syncStartsOver()
    UIManager:nextTick(function()
        info(_("This book's saved places were damaged. Whereabouts went back to the last good copy, so your latest changes may be missing."))
    end)
end

-- Book-data edits that mark it for saving.
function Whereabouts:addMention(D, m)
    local n = #D.mentions
    bookdata.add_mention(D, m)
    if #D.mentions ~= n then self.book_dirty = true end
end

function Whereabouts:addPlace(D, row)
    local key = "g" .. row.id
    if not D.places[key] then self.book_dirty = true end
    return bookdata.add_place(D, row)
end

-- Writes the sidecar file, only when the book data changed.
function Whereabouts:saveBook()
    if not (self.book and self.book_settings and self.book_dirty) then return end
    if self.pack then self.book.pack_version = self.pack.manifest.version end
    local dir = self:bookFile()
    if dir then util.makePath(dir) end
    self.book_settings:saveSetting("data", self.book)
    self.book_settings:flush()
    self.book_dirty = false
    self:syncChanged()
end

-- Reading position for the spoiler guard, and whether it is real. When it
-- cannot be determined (no chapter support, e.g. PDF, or an error) it fails
-- closed to {ch = 0, off = 0} and returns false: callers must not record a
-- mention at that position.
function Whereabouts:currentPos()
    local C = self:chapters()
    if not C:supported() then return { ch = 0, off = 0 }, false end
    local ok, pos = pcall(C.current_pos, C)
    if ok and type(pos) == "table" then return pos, true end
    logger.warn("Whereabouts: current_pos failed", pos)
    return { ch = 0, off = 0 }, false
end

-- Where the reader is, for viewmodel: position (pos: one worked out already),
-- spoiler guard and number of chapters.
function Whereabouts:at(pos)
    local C = self:chapters()
    local ok, n = pcall(function() return C:supported() and C:count() or nil end)
    return { pos = pos or (self:currentPos()), guard = self:guardOn(), chapters = ok and n or nil, offline = true }
end

function Whereabouts:closePack()
    if self.source then self.source:clear() end
    if self.pack then self.pack:close() end
    self.pack, self.gaz, self.source, self.matcher = nil, nil, nil, nil
end

function Whereabouts:onCloseDocument()
    if self.ai and self.ai.auto then self:guarded("setScanDue", true) end -- goes on the next time
    self:aiStop(self.ai) -- cancels its request; a late reply is thrown away
    local noted, why = pcall(self.sleepRemember, self)
    if not noted then logger.warn("Whereabouts: the last book was not noted:", why) end
    self:saveBook()
    -- Only when the map was used, or a scanned book is not in My Atlas yet: nothing else
    -- is loaded just for this while closing.
    local new, missing = pcall(self.missingFromAtlas, self)
    if self.pack and self.book or new and missing then
        local ok, err = pcall(self.collectPlaces, self)
        if not ok then logger.warn("Whereabouts: places not collected:", err) end
    end
    if self.book and self:syncOn() then
        self:guarded("syncBook", false, true)
        self:guarded("syncPlaces")
    end
    self:mapStop() -- what is downloaded is kept
    self:dropPicture()
    bookmap.skip = {}
    self:closePack()
    self.book, self.book_settings, self.book_dirty, self.chap = nil, nil, nil, nil
    self.sync_item = nil
end

-- Map ----------------------------------------------------------------------------

-- Whether the map has a Fade Map switch: yes, until the reader takes it away.
function Whereabouts:fadeSwitch()
    return self.settings:readSetting("fade_switch") ~= false
end

-- Whether a page that names no place shows the last one mentioned: yes, until the
-- reader turns it off. Then the map opens on the chapter there, and says nothing.
function Whereabouts:lastMentioned()
    return self.settings:readSetting("last_mentioned") ~= false
end

-- Whether Page view has the card that goes from one of the page's places to the next:
-- yes, until the reader turns it off. Then it opens where most of them are.
function Whereabouts:pageCard()
    return self.settings:readSetting("page_card") ~= false
end

-- The view the map opens on: "page", "chapter" or "book" (Settings, Map Opens On).
-- nil (Default): the page, or the chapter or book when there is nothing to show.
function Whereabouts:openOn()
    local s = self.settings:readSetting("open_on")
    return (s == "page" or s == "chapter" or s == "book") and s or nil
end

-- Whether the world map has a scale: yes, until the reader turns it off.
function Whereabouts:mapScale()
    return self.settings:readSetting("map_scale") ~= false
end

-- center nil: the map fits its pins. Only Show on Map passes a centre.
-- opts: views, focus, home, fit_zoom, on_hold (see MapWidget), view (becomes self.view,
-- with the widget added) and, for a map that is not the book's (My Atlas), on_list,
-- on_shuffle and on_card(pin): what those buttons and a tap on a place do. Returns the widget, or nil when it could not open.
function Whereabouts:showMap(pins, center, zoom, title, opts)
    opts = opts or {}
    local MapWidget = require("whereabouts/mapwidget")
    local widget
    local ok, err = pcall(function()
        widget = MapWidget:new{
            source = opts.source or self.source,
            wrap = opts.wrap,
            pins = pins,
            center = center,
            zoom = zoom,
            title = title,
            views = opts.views or nil,
            focus = opts.focus or nil,
            home = opts.home or nil,
            first = opts.first,
            fit_zoom = opts.fit_zoom or nil,
            steps = opts.steps or nil,
            on_hold = opts.on_hold,
            on_list = opts.on_list or function() self:guarded("openList") end,
            list_always = opts.on_list ~= nil,
            on_shuffle = opts.on_shuffle,
            on_maps = opts.on_maps,
            hide_pins = not opts.on_card and self.pins_hidden or false,
            on_pins_toggle = not opts.on_card and function(hidden) self.pins_hidden = hidden end or nil,
            fade_switch = self:fadeSwitch(),
            fade_map = self.settings:isTrue("fade_map"),
            on_fade_toggle = function(faded)
                self.settings:saveSetting("fade_map", faded)
                self.settings:flush()
            end,
            bold_labels = self.settings:isTrue("bold_names"),
            scale = self:mapScale(),
            book_countries = opts.book_countries,
            on_pin_tap = function(pin, others)
                if others then self:choosePin(pin, others, opts.on_card)
                elseif opts.on_card then opts.on_card(pin)
                else self:showPlaceCard(pin) end
            end,
            on_close = function()
                if self.view and self.view.widget == widget then self.view = nil end
            end,
        }
        UIManager:show(widget)
    end)
    if not ok then
        logger.warn("Whereabouts: cannot show map", err)
        info(_("Whereabouts could not open the map."))
        return nil
    end
    self.view = opts.view or { kind = "lookup" }
    self.view.widget = widget
    return widget
end

-- A tap on pins too close together to tell apart: asks which one is meant.
-- on_card(pin): what to do then (nil: its card).
function Whereabouts:choosePin(pin, others, on_card)
    local dialog
    local buttons = {}
    for i, p in ipairs({ pin, unpack(others) }) do
        if i > PICK_MAX then break end
        buttons[i] = { {
            text = p.label == p.place.name and p.label or T("%1 (%2)", p.label, p.place.name),
            align = "left",
            callback = function()
                UIManager:close(dialog)
                if on_card then on_card(p) else self:showPlaceCard(p) end
            end,
        } }
    end
    dialog = ButtonDialog:new{
        title = #others < PICK_MAX and _("Places here") or _("Places here (zoom in to see more)"),
        buttons = buttons,
    }
    UIManager:show(dialog)
end

function Whereabouts:onWhereaboutsOpen()
    self:guarded("openMap")
    return true
end

function Whereabouts:onWhereaboutsList()
    self:guarded("openList")
    return true
end

function Whereabouts:onWhereaboutsAtlas()
    self:guarded("openCollection")
    return true
end

function Whereabouts:onWhereaboutsGuard()
    self:guarded("switchGuard")
    return true
end

-- From a gesture, where no tick shows which way it went.
function Whereabouts:switchGuard()
    self:setGuard(not self:guardOn())
    UIManager:show(require("ui/widget/notification"):new{
        text = self:guardOn() and _("Spoiler Guard is on.") or _("Spoiler Guard is off."),
    })
end

function Whereabouts:onWhereaboutsSync()
    if self:syncOn() then self:guarded("syncNow")
    else info(_("This device has no Coordinates yet. Set them up under Whereabouts → Settings → Coordinates.")) end
    return true
end

-- The items to go through to the one with this id, wherever the reader's menu has it.
local function menu_path(items, id, depth)
    for _, item in ipairs(items) do
        if item.id == id then return { item } end
        if type(item.sub_item_table) == "table" and depth < 5 then
            local path = menu_path(item.sub_item_table, id, depth + 1)
            if path then table.insert(path, 1, item) return path end
        end
    end
end

-- KOReader's own menu, opened at Whereabouts: Back goes up as usual.
function Whereabouts:onWhereaboutsMenu()
    self:guarded("openMenu")
    return true
end

function Whereabouts:openMenu()
    local menu = self.ui.menu
    if not menu.tab_item_table then menu:setUpdateItemTable() end
    for tab, items in ipairs(menu.tab_item_table) do
        local path = menu_path(items, "whereabouts", 1)
        if path then
            menu:onShowMenu(tab)
            local shown = menu.menu_container[1]
            for _, item in ipairs(path) do shown:onMenuSelect(item) end
            return
        end
    end
    menu:onShowMenu() -- the reader has taken Whereabouts out of the menu
end

-- The book map: what Gemini confirmed and the places the reader chose. With
-- nothing to show it is the plain world map.

-- scope: the view to open on, see bookModel (nil: the page). target (Show on
-- Map): the place to open on, { key, place, label, pos, found }; it is on the map
-- in every view, and found is set when it is not in the book yet. map_id: the map
-- the reader picked ("world" or a book map); nil: the one most places are on.
-- empty: "page" or "chapter", which may be shown without places, see bookModel.
function Whereabouts:openMap(scope, target, map_id, empty)
    if not self:getPack() then return end -- also for its place list, on the book's map too
    local D = self:getBook()
    local at = self:at()
    -- Show on Map opens on the page it was chosen on; otherwise the reader's choice.
    -- A view the reader chose stays, even with no places to show.
    if not scope and not target and self:openOn() then
        scope = self:openOn()
        empty = empty or scope
    end
    local view = { kind = "book", at = at, page = "", scope = scope, map_by_hand = map_id ~= nil, empty = empty }
    for k, v in pairs(target or {}) do view[k] = v end
    if self:chapters():supported() then
        local ok, text = pcall(self:chapters().page_text, self:chapters(), true)
        if ok and type(text) == "string" then view.page = text end
    end
    view.at = viewmodel.with_page_names(D, view.at, view.page)
    -- A book map whose picture cannot be read gives way to the next best map.
    local picture, failed
    for _ = 1, bookdata.MAX_MAPS + 1 do
        view.map = map_id or self:pickMap(D, view)
        if view.map == bookmap.WORLD then break end
        picture = self:pictureSource(D, view.map, true)
        if picture then break end
        failed = true
        if map_id then view.map = bookmap.WORLD break end
    end
    if failed then
        info(picture and _("One of the book's maps could not be read. Another map is shown instead.")
            or _("The book's map could not be read. The world map is shown instead."))
    end
    local model = self:bookModel(D, view)
    local center = model.target and { lon = model.target.place.lon, lat = model.target.place.lat }
    local widget = self:showMap(model.pins, center, center and LOOKUP_ZOOM, model.title, {
        views = model.views, focus = model.focus, home = model.home, fit_zoom = model.fit_zoom,
        steps = model.steps,
        book_countries = model.countries,
        first = model.target and model.target.place.key or nil,
        -- A place added by holding goes at a real position: not on the book's map.
        on_hold = not picture and function(lon, lat) self:guarded("addPlaceAt", lon, lat) end or nil,
        source = picture, wrap = not picture,
        on_maps = bookmap.active(D) and function() self:guarded("chooseShownMap") end or nil,
        view = view,
    })
    if widget and model.note then widget:say(model.note) end
    if widget and not target and (self:offerScan(D) or self:offerMapUpdate()) then return end
    if not widget or #model.pins > 0 or model.views then return end
    if self.ai then
        info(_("No places yet. They will appear here as the scan goes on."))
        return
    end
    if view.map == bookmap.first(D) and viewmodel.book_map(D, viewmodel.on_map(at))[1] then
        -- The reader's own choice of map: no message to tap away.
        widget:say({ text = _("No places on this map so far") })
    elseif viewmodel.book_map(D, at)[1] and not viewmodel.book_map(D, viewmodel.on_map(at))[1] then
        info(_("All the places so far are hidden from the map. Show them again from the List of Places."))
    elseif at.guard and bookdata.list_changed(D, "ai", at.chapters) then
        info(_("The chapters have changed since the scan, so Spoiler Guard hides its places. Scan the book again."))
    elseif not self:chapters():supported() then
        info(_("No places yet. Select a name in the text and choose Show on Map."))
    elseif at.guard and viewmodel.book_map(D, { pos = at.pos, guard = false, chapters = at.chapters, offline = true })[1] then
        info(_("No places have come up by this page. They appear on the map as you read."))
    elseif next(D.places) and not self:anyPlaceOn(D, view.map) then
        -- The book has places, just none this map can show.
        if view.map ~= bookmap.WORLD then
            local m = bookdata.map(D, view.map)
            info(m and m.read and _("None of the book's places are on this map.")
                or _("The book's places are not pinned on this map yet. Choose Scan Book for Places to finish the scan."))
        elseif bookmap.active(D) then
            info(_("None of these places are on the world map. Choose another with the Maps button."))
        else
            info(_("This book's places aren't on the world map. Choose its maps under This Book → Book's Maps."))
        end
    else
        info(_("No places yet. Choose Scan Book for Places to find them."))
    end
end

-- True when map_id can show at least one of the book's places.
function Whereabouts:anyPlaceOn(D, map_id)
    for _k, p in pairs(D.places) do
        if bookmap.position(D, p, map_id) then return true end
    end
    return false
end

-- How many pages back to look for a place when the page names none.
local PAGES_BACK = 10

local SCOPES = { "page", "chapter", "book" }
local VIEWS = { page = _("Page"), chapter = _("Chapter"), book = _("Book") }

-- The last place named on the pages before this one, as a list of one mention
-- (empty: none). story: the pins to choose from, if any. view.before keeps the texts.
-- Further back than PAGES_BACK, even in an earlier chapter, it is the last place the
-- scan found before this page. pins: the places the map can show.
function Whereabouts:mentionedBefore(D, view, story, pins)
    if not self:lastMentioned() then return {} end
    local wanted = {}
    for _, pin in ipairs(story) do wanted[pin.place.key] = true end
    local C = self:chapters()
    if C:supported() then
        local found = self:namedOnPagesBefore(D, view, story, wanted)
        if found then return { found } end
    end
    if view.key then return {} end -- Show on Map: the place chosen on this page
    local shown = {}
    for _, pin in ipairs(pins or {}) do shown[pin.place.key] = true end
    local visible = viewmodel.visible(D, view.at)
    for pass = 1, #story > 0 and 2 or 1 do
        for i = #visible, 1, -1 do
            local m = visible[i]
            if shown[m.key] and (pass == 2 or #story == 0 or wanted[m.key])
                and m.ch and m.off and not bookdata.before(view.at.pos, m) then
                return { { key = m.key } }
            end
        end
    end
    return {}
end

function Whereabouts:namedOnPagesBefore(D, view, story, wanted)
    local C = self:chapters()
    view.before = view.before or {}
    for n = 1, PAGES_BACK do
        if view.before[n] == nil then
            local ok, text = pcall(C.text_before, C, n)
            view.before[n] = ok and text or false
        end
        if not view.before[n] then break end
        local found = viewmodel.page_mentions(D, view.at, view.before[n])
        for i = #found, 1, -1 do
            if #story == 0 or wanted[found[i].key] then return found[i] end
        end
    end
    return nil
end

-- Gives every pin its symbol. The offline map knows how big a town is.
function Whereabouts:addSymbols(D, pins)
    local ids = {}
    for _, pin in ipairs(pins) do
        if type(pin.place.id) == "number" then ids[#ids + 1] = pin.place.id end
    end
    local ok, rows = pcall(self.gaz.details, self.gaz, ids)
    if not ok then
        logger.warn("Whereabouts: no place details", rows)
        rows = {}
    end
    for _, pin in ipairs(pins) do
        pin.symbol = symbols.of(pin.place, rows[pin.place.id], D.ai and D.ai.capitals, pin.label)
        -- Only an "other" place may be given another symbol by the reader (Change Symbol).
        if pin.symbol == "other" then
            pin.can_change_symbol = true
            local chosen = D.edits.symbols and D.edits.symbols[pin.place.key]
            if chosen and symbols.READER[chosen] then pin.symbol = chosen end
        end
    end
    return pins
end

-- What the map shows. It opens on the page being read: the places named there,
-- or else the last one named before it. With neither it opens on the chapter,
-- or else the whole book (view.scope says which).
-- Its switch goes to every view. A page or chapter without places shows none when the
-- reader goes there (view.empty names it). A PDF has only the views with places.
-- false: no switch, see MapWidget:update.
-- The pin of the place Show on Map opened the map on (view.key), or nil.
function Whereabouts:targetPin(D, view, pins)
    if not view.key then return nil end
    for _, pin in ipairs(pins) do
        if pin.place.key == view.key then return pin end
    end
    local place = D.places[view.key] or view.place
    if not place then return nil end
    local pin = self:lookupPin(D, view.key, view.label, view.pos) or { place = place, count = 0, label = view.label }
    return self:addSymbols(D, { pin })[1]
end

function Whereabouts:bookModel(D, shown_view)
    -- The view itself, but without the places hidden from the map.
    local view = setmetatable({}, { __index = function(_t, k)
        if k == "at" then return viewmodel.on_map(shown_view.at) end
        return shown_view[k]
    end, __newindex = shown_view })
    -- Only the places the map in use can show, where it shows them.
    local pins = bookmap.pins(D, self:addSymbols(D, viewmodel.book_map(D, view.at)), view.map)
    local target = self:targetPin(D, view, pins)
    if target then target = bookmap.pins(D, { target }, view.map)[1] end
    if #pins == 0 and not target then
        return { pins = pins, title = _("Book map"), views = false, focus = false, home = false, fit_zoom = false }
    end
    -- What the book calls the countries, for the map's own names of them ("Siam").
    local countries = {}
    for _, pin in ipairs(pins) do
        if pin.symbol == "country" and pin.place.country then countries[pin.place.country] = pin.label end
    end
    local chapter = viewmodel.chapter_mentions(D, view.at)
    local in_chapter = viewmodel.pins_of(pins, chapter)
    -- Where the chapter is set. A place named in passing may be a world away:
    -- it gets its pin, but the map does not open on it.
    local main, clear, centre = viewmodel.main_area(in_chapter, chapter)
    local story = viewmodel.with_near(clear and main or in_chapter, pins, centre)
    local page = viewmodel.page_mentions(D, view.at, view.page)
    local on_page = {} -- the places the page itself names, in its order
    do
        local drawn, seen = {}, {}
        for _i, pin in ipairs(pins) do drawn[pin.place.key] = pin end
        for _i, m in ipairs(page) do
            if drawn[m.key] and not seen[m.key] then
                seen[m.key] = true
                on_page[#on_page + 1] = drawn[m.key]
            end
        end
    end
    -- A page that names no place, or only one far from the story, also gets the
    -- last place of the story named before it, and the map opens on that.
    local earlier, none = nil, #page == 0
    if #page == 0 or clear and #viewmodel.pins_of(story, page) == 0 then
        local before = self:mentionedBefore(D, view, story, pins)
        earlier = before[1]
        for _, m in ipairs(page) do before[#before + 1] = m end
        page = before
    end
    local shown = { page = viewmodel.pins_of(pins, page), chapter = in_chapter, book = pins }
    local scope = view.scope or "page"
    -- A chapter with no places so far shows the last place mentioned before it.
    local chapter_earlier
    if scope == "chapter" and #in_chapter == 0 and not target then
        chapter_earlier = earlier or self:mentionedBefore(D, view, {}, pins)[1]
        if chapter_earlier then shown.chapter = viewmodel.pins_of(pins, { chapter_earlier }) end
    end
    if target then
        -- It was selected on this page, so the map opens on the page; every view shows it.
        local function has(list)
            for _, pin in ipairs(list) do if pin.place.key == target.place.key then return true end end
            return false
        end
        for _, s in ipairs(SCOPES) do
            if not has(shown[s]) then shown[s][#shown[s] + 1] = target end
        end
    end
    local empty = view.empty == scope and #shown[scope] == 0
    if not empty then
        view.empty = nil
        if scope == "page" and #shown.page == 0 then scope = "chapter" end
        if scope == "chapter" and #shown.chapter == 0 then scope = "book" end
    end
    view.scope = scope

    local views, paged = {}, self:chapters():supported()
    for _, other in ipairs(SCOPES) do
        if paged or #shown[other] > 0 then
            views[#views + 1] = { text = VIEWS[other], current = other == scope,
                callback = function() self:guarded("switchScope", other) end }
        end
    end
    local focus
    if empty then
        focus = main or #in_chapter > 0 and in_chapter or pins -- where the story is
    elseif scope == "page" then
        focus = clear and viewmodel.pins_of(story, page) or {}
        if #focus == 0 then focus = viewmodel.main_area(shown.page, page) end
        if focus and #focus == #shown.page then focus = nil end
    elseif scope == "chapter" then
        focus = main
    end
    -- Said when the map opens on a place that is not on the page. Nothing is said when
    -- the reader has turned Last Place Mentioned off.
    local note
    local none_here = bookdata.refused_share(D, view.at.pos.ch) == 1 and _("Gemini would not read this chapter")
        or _("No places in this chapter so far")
    if empty then
        note = self:lastMentioned() and { text = scope == "page" and _("No places on this page") or none_here } or nil
    elseif scope == "page" and earlier and not target then
        for _i, pin in ipairs(shown.page) do
            if pin.place.key == earlier.key then
                note = { above = none and _("No places on this page") or nil, text = _("Last Place Mentioned:"),
                    name = pin.label or pin.place.name }
            end
        end
    elseif scope == "chapter" and chapter_earlier and #shown.chapter > 0 then
        local pin = shown.chapter[1]
        note = { above = none_here, text = _("Last Place Mentioned:"),
            name = pin.label or pin.place.name }
    end
    local home = viewmodel.latest(D, view.at, focus or scope == "book" and story or shown[scope], page)
        or viewmodel.latest(D, view.at, shown[scope], page)
    return {
        target = target,
        pins = shown[scope],
        title = target and target.place.name or "",
        note = note,
        countries = countries,
        views = views,
        focus = focus or false,
        home = target and target.place or home or false,
        -- More than one place on the page: the map offers them one after another.
        steps = scope == "page" and self:pageCard() and #on_page > 1 and on_page or false,
        fit_zoom = scope == "page" and LOOKUP_ZOOM or false,
    }
end

-- The map stays where it is, so the reader sees what else is around there.
function Whereabouts:switchScope(scope)
    local view = self.view
    if not (view and view.kind == "book") then return end
    view.scope = scope
    view.empty = scope
    -- Another view may live on another map, unless the reader picked one.
    local D = self:getBook()
    local map = not view.map_by_hand and not view.key and self:pickMap(D, view)
    if map and map ~= view.map then
        self:reopenMap()
        -- Say so, so the change is no surprise; the message goes by itself.
        local name = map == bookmap.WORLD and _("World Map") or self:mapTitle(bookdata.map(D, map))
        UIManager:show(InfoMessage:new{ text = T(_("Map changed to %1"), name), timeout = 2 })
        return
    end
    local model = self:refreshView()
    if model then view.widget:say(model.note) end
end

-- Re-renders the open map from self.view, without rescanning the book.
function Whereabouts:refreshView(refit)
    self:refreshList()
    local view = self.view
    if not (view and view.widget) then return end
    local D = self:getBook()
    if view.kind == "book" then
        local scope = view.scope
        local model = self:bookModel(D, view)
        -- A map opened before a scan found anything goes to its first places,
        -- and one whose page or chapter has none left to the next view.
        if not view.widget.views and #model.pins > 0 or view.scope ~= scope then refit = true end
        view.widget:update{ pins = model.pins, title = model.title, views = model.views,
            focus = model.focus, home = model.home, fit_zoom = model.fit_zoom, refit = refit,
            steps = model.steps,
            book_countries = model.countries }
        return model
    end
end

-- Ranking ----------------------------------------------------------------------

-- Copy of rows (the gazetteer caches its result tables), best first.
local function ranked(rows, ctx)
    local out = {}
    for i, r in ipairs(rows) do out[i] = r end
    return rank.sort(out, ctx)
end

function Whereabouts:bookContext(D, pos)
    return rank.context(bookdata.places_of(D, bookdata.visible(D, pos, self:guardOn())))
end

-- Gazetteer rows ranked by the book's context at pos, best first (a copy).
-- Confirmed places say best where the book is set; without any, guesses do.
function Whereabouts:rankedRows(D, rows, pos)
    local at = self:at(pos)
    at.offline = nil
    local confirmed = bookdata.places_of(D, viewmodel.visible(D, at))
    local ctx = #confirmed > 0 and rank.context(confirmed) or self:bookContext(D, pos)
    return ranked(rows, ctx), ctx
end

-- Show on Map --------------------------------------------------------------------

local function contains_word(haystack, needle)
    return (" " .. haystack .. " "):find(" " .. needle .. " ", 1, true) ~= nil
end

-- Candidates for a selection's norm: the gazetteer first, then the names
-- matched on this page that contain it as a whole word. Returns the rows and,
-- per row, the page norm it came from (nil for a direct hit).
function Whereabouts:candidates(norm)
    local rows = self:placesFor(norm)
    if #rows > 0 then return rows, {} end
    -- "the Gila": the river, or else whatever goes by the name alone.
    local bare = norm:match("^the (.+)$")
    if bare then
        rows = self:featuresFor(bare)
        if #rows == 0 then rows = self:placesFor(bare) end
        if #rows > 0 then return rows, {} end
    end
    local C = self:chapters()
    if not C:supported() then return {}, {} end
    local ok, text = pcall(C.page_text, C)
    if not ok or type(text) ~= "string" then return {}, {} end
    local out, from, seen = {}, {}, {}
    for _, m in ipairs(self.matcher:find(text)) do
        if contains_word(m.norm, norm) then
            for _, r in ipairs(self:placesFor(m.norm)) do
                if not seen[r.id] then
                    seen[r.id] = true
                    out[#out + 1] = r
                    from[r] = m.norm
                end
            end
        end
    end
    return out, from
end

function Whereabouts.pick_label(p)
    local where = {}
    for _, s in ipairs({ p.admin1, p.country_name }) do
        if s and s ~= "" then where[#where + 1] = s end
    end
    local label = p.name or ""
    if #where > 0 then label = label .. " — " .. table.concat(where, ", ") end
    if p.kind and p.kind ~= "" then label = label .. " (" .. p.kind .. ")" end
    return label
end

function Whereabouts:showOnMap(selection)
    self:guarded("lookupSelection", selection)
end

function Whereabouts:lookupSelection(selection)
    local P = self:getPack()
    if not P then return end
    local cleaned = matcher.clean_selection(selection)
    local norm = P.fold.fold(cleaned)
    if norm == "" then return end
    local D = self:getBook()
    local pos, pos_known = self:currentPos()

    -- Opened directly: the reader chose the place before, or Gemini confirmed
    -- one place for the name. Nothing is saved.
    local key = bookdata.choice(D, norm) or viewmodel.ai_place(D, norm, self:at(pos))
    if key then return self:openPlace(D, D.places[key], cleaned, pos) end

    -- In a fictional world the real world's places of the same name are no use.
    if bookdata.kind(D) == "invented" then
        for k, p in pairs(D.places) do
            if p.norm == norm or (p.name and P.fold.fold(p.name) == norm) then return self:openPlace(D, D.places[k], cleaned, pos) end
        end
        info(T(_("“%1” is not one of this book's places."), cleaned))
        return
    end

    -- "Bangor, Maine": the words beside the name say which one.
    local head, tail = cleaned:match("^(.-)%s*[,%(]%s*(.+)$")
    local page
    if head and P.fold.fold(head) ~= "" then
        page = head .. ", " .. tail
        cleaned, norm = head, P.fold.fold(head)
    end
    local rows, from = self:candidates(norm)
    if #rows == 0 then
        UIManager:show(ConfirmBox:new{
            text = T(_("“%1” is not on the offline map. Search for it under another name?"), cleaned),
            ok_text = _("Search…"),
            ok_callback = function()
                UIManager:nextTick(function()
                    self:searchPlace(T(_("Where is “%1”?"), cleaned), "lookupSearched",
                        { text = cleaned, norm = norm, pos = pos, pos_known = pos_known })
                end)
            end,
        })
        return
    end
    if not page and self:chapters():supported() then
        local ok, text = pcall(self:chapters().page_text, self:chapters())
        page = ok and type(text) == "string" and text or nil
    end
    -- Opened without asking, so it is not the reader's choice: nothing is saved
    -- until they add it from its card.
    local function open(row)
        local place = {}
        for k, v in pairs(row) do place[k] = v end
        place.key = "g" .. row.id
        self:openPlace(D, D.places[place.key] or place, cleaned, pos,
            { row = row, text = cleaned, norm = norm, pos = pos, pos_known = pos_known })
    end
    local sure, likely = rank.named_region(rows, cleaned, page or "", P.fold.fold)
    if sure and not from[sure] then
        return open(sure)
    end

    local list, ctx = self:rankedRows(D, rows, pos)
    if not from[list[1]] and not likely and rank.clear(list, ctx) then return open(list[1]) end
    for i, r in ipairs(list) do
        if likely and r.id == likely.id then table.insert(list, 1, table.remove(list, i)) break end
    end
    self:showPickList(cleaned, list, function(place)
        -- Not D: another device's map may have come in meanwhile.
        self:guarded("placeChosen", self:getBook(), place, cleaned, norm, pos, from[place], pos_known)
    end, { text = _("Search…"), callback = function()
        self:searchPlace(T(_("Where is “%1”?"), cleaned), "lookupSearched",
            { text = cleaned, norm = norm, pos = pos, pos_known = pos_known })
    end })
end

-- Adds the place Show on Map opened by itself (see lookupSelection).
function Whereabouts:addFound(found)
    self:placeChosen(self:getBook(), found.row, found.text, found.norm, found.pos, nil, found.pos_known)
end

-- The reader searched for the place of a word under another name. what: the
-- word as looked up { text, norm, pos, pos_known }.
function Whereabouts:lookupSearched(what, row)
    self:placeChosen(self:getBook(), row, what.text, what.norm, what.pos, nil, what.pos_known)
end

-- "Which “name”?": the first PICK_MAX places of list (ranked rows), one per
-- row. A tap closes the list, then calls on_choice(place). extra: an optional
-- last row { text, callback }, called after the list closes.
function Whereabouts:showPickList(name, list, on_choice, extra)
    local dialog
    local buttons = {}
    for i = 1, math.min(PICK_MAX, #list) do
        local place = list[i]
        buttons[#buttons + 1] = { {
            text = self.pick_label(place),
            align = "left",
            callback = function()
                UIManager:close(dialog)
                on_choice(place)
            end,
        } }
    end
    if extra then
        buttons[#buttons + 1] = { {
            text = extra.text,
            align = "left",
            callback = function()
                UIManager:close(dialog)
                extra.callback()
            end,
        } }
    end
    dialog = ButtonDialog:new{
        title = T(_("Which “%1”?"), name),
        buttons = buttons,
    }
    UIManager:show(dialog)
end

-- The reader picked place for a looked-up word: saves the choice and shows it.
-- page_norm: the name matched on the page, when the place was found through
-- it. pos_known: false when the reading position is unknown (PDF, or an
-- error): the choice is kept, but no mention at a fictional position. source:
-- the mention's source, "lookup" by default ("manual" for Add a place).
function Whereabouts:placeChosen(D, place, cleaned, norm, pos, page_norm, pos_known, source)
    local key = self:addPlace(D, place)
    if page_norm and page_norm ~= norm then bookdata.confirm_name(D, page_norm, key) end
    bookdata.confirm_name(D, norm, key)
    self.book_dirty = true
    if pos_known then
        self:addMention(D, {
            key = key, text = cleaned, norm = norm,
            ch = pos.ch, off = pos.off, source = source or "lookup",
        })
    end
    self:saveBook()
    self:openPlace(D, D.places[key], cleaned, pos)
end

-- Opens the book map on one place, with the page, chapter and book views. A
-- map already open (adding a place by holding it) gives way. Saves nothing.
function Whereabouts:openPlace(D, place, cleaned, pos, found)
    -- A fictional place no map can show: its card says so.
    if not bookmap.home(D, place) then
        local pin = self:lookupPin(D, place.key, cleaned, pos) or { place = place, count = 0, label = cleaned }
        return self:showPlaceCard(self:addSymbols(D, { pin })[1])
    end
    if self.view and self.view.widget then UIManager:close(self.view.widget) end
    self.view = nil
    self:openMap(nil, { key = place.key, place = place, label = cleaned, pos = pos, found = found })
end

-- The Show on Map pin for place key, with its count of visible mentions;
-- nil when the place is gone.
function Whereabouts:lookupPin(D, key, label, pos)
    local p = D.places[key]
    if not p then return nil end
    local count = 0
    for _, pin in ipairs(viewmodel.book_map(D, self:at(pos))) do
        if pin.place == p then count = pin.count end
    end
    return { place = p, count = count, label = label }
end

-- About --------------------------------------------------------------------------

function Whereabouts:pluginVersion()
    local ok, meta = pcall(dofile, (self.path or ".") .. "/_meta.lua")
    return ok and type(meta) == "table" and meta.version or "?"
end

function Whereabouts:showAbout()
    local text = T(_("Whereabouts %1"), self:pluginVersion())
    local P, code = self.pack, nil
    if not P then P, code = pack.open(self:packDir()) end
    if P then
        text = text .. "\n" .. self:mapAboutText(tostring(P.manifest.version))
        if P.manifest.attribution then text = text .. "\n\n" .. P.manifest.attribution end
        if P ~= self.pack then P:close() end
    else
        text = text .. "\n\n" .. _(pack.MESSAGES[code])
    end
    info(text)
end

require("whereabouts/ui_edits").install(Whereabouts)
require("whereabouts/ui_mentions").install(Whereabouts)
require("whereabouts/ui_list").install(Whereabouts)
require("whereabouts/ui_settings").install(Whereabouts)
require("whereabouts/ui_map").install(Whereabouts)
require("whereabouts/ui_ai").install(Whereabouts)
require("whereabouts/ui_offline").install(Whereabouts)
require("whereabouts/ui_setup").install(Whereabouts)
require("whereabouts/ui_progress").install(Whereabouts)
require("whereabouts/ui_scans").install(Whereabouts)
require("whereabouts/ui_bookmap").install(Whereabouts)
require("whereabouts/ui_sleep").install(Whereabouts)
require("whereabouts/ui_here").install(Whereabouts)
require("whereabouts/ui_poster").install(Whereabouts)
require("whereabouts/ui_collection").install(Whereabouts)
require("whereabouts/ui_sync").install(Whereabouts)
require("whereabouts/ui_syncall").install(Whereabouts)
require("whereabouts/ui_home").install(Whereabouts)

return Whereabouts
