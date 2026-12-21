-- Map Sleep Screen (a mixin on Whereabouts). Device-only (KOReader UI modules).
--
-- When the reader turns it on, the sleep screen is the book's map: its places up
-- to the page being read, always as Spoiler Guard would show them, with a strip
-- below of the cover, the title, the chapter, a line of the book and how far the
-- reader is. The map is close up on where the story is, unless the reader wants all
-- of it, or My Atlas. A book with no places gets a plain map. Nothing is sent anywhere.
--
-- KOReader has no way for a plugin to add a kind of sleep screen, so this wraps
-- Screensaver:setup. When the setting is on and a book is open, it hands
-- KOReader a picture as if it were the book's cover; KOReader then shows it with
-- its own turning, refreshing and unlocking. On a poweroff or reboot screen, for
-- a book excluded from sleep screens, or if anything fails, KOReader's own sleep
-- screen is left as it is.
local DataStorage = require("datastorage")
local Device = require("device")
local LuaSettings = require("luasettings")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local T = require("ffi/util").template
local _ = require("gettext")
local N_ = _.ngettext

local bookdata = require("whereabouts/bookdata")
local bookmap = require("whereabouts/bookmap")
local collection = require("whereabouts/collection")
local viewmodel = require("whereabouts/viewmodel")

local SOLID = 0.85 -- how much of the map the box on it hides
local STRIP, QUOTED = 0.15, 0.21 -- (with a line of the book) share of the screen's height for the cover, title, chapter and progress

local M = {}

-- Paints text at x, y no wider than w; returns its height.
local function text_at(bb, text, face, x, y, w, bold)
    local tw = require("ui/widget/textwidget"):new{ text = text, face = face, bold = bold, max_width = w }
    local h = tw:getSize().h
    tw:paintTo(bb, x, y)
    tw:free()
    return h
end

-- The settings, when no book is open.
function M.saved()
    return LuaSettings:open(DataStorage:getSettingsDir() .. "/whereabouts.lua")
end

-- On a Kindle with ads KOReader leaves the sleep screen to Amazon, and never asks
-- for a picture. While Map Sleep Screen is on, KOReader draws it there too, as on
-- any other Kindle. With no book open the saved setting is asked.
function M.past_ads(dev)
    if dev.isSpecialOffers ~= true or not dev.supportsScreensaver or dev.whereabouts_supports then return end
    dev.whereabouts_supports = dev.supportsScreensaver
    dev.supportsScreensaver = function(d)
        local reader = package.loaded["apps/reader/readerui"]
        local wb = reader and reader.instance and reader.instance.whereabouts
        local on
        if wb and wb.sleepScreenOn then on = wb:sleepScreenOn() else on = M.saved():isTrue("sleep_screen") end
        return on or d:whereabouts_supports()
    end
end

function M.install(Whereabouts)
    M.past_ads(Device)

    function Whereabouts:sleepScreenOn()
        return self.settings:isTrue("sleep_screen")
    end

    -- "book" (the default) or "atlas".
    function Whereabouts:sleepMap()
        return self.settings:readSetting("sleep_map") == "atlas" and "atlas" or "book"
    end

    -- Whether the book's map is shown close up, on where the story is: yes, until turned off.
    function Whereabouts:sleepCloseUp()
        return self.settings:readSetting("sleep_close_up") ~= false
    end

    -- Whether My Atlas goes to another of its places at each sleep: yes, until turned off.
    function Whereabouts:sleepRotate()
        return self.settings:readSetting("sleep_rotate") ~= false
    end

    -- Whether that place comes with a line of a book that names it: yes, until turned off.
    function Whereabouts:sleepQuotes()
        return self.settings:readSetting("sleep_quotes") ~= false
    end

    -- Whether the map of the whole book comes up when the reader finishes it.
    function Whereabouts:endMapOn()
        return self.settings:readSetting("end_map") ~= false
    end

    -- Whether KOReader draws the sleep screen here. On Android and PocketBook the device
    -- shows its own, which no plugin can change.
    function Whereabouts:sleepScreenHere()
        return Device.isSpecialOffers == true or not Device.supportsScreensaver or Device:supportsScreensaver() == true
    end

    function Whereabouts:endMapItem()
        return {
            text = _("Endpaper Map (Hold for Info)"),
            help_text = _("Like the maps printed inside the covers of a book. When you finish a scanned book, a map of all its places comes up, once for each book, and is saved as a picture on this device, in koreader/whereabouts_maps.\n\nIt works with the sleep screen on or off."),
            checked_func = function() return self:endMapOn() end,
            callback = function()
                self.settings:saveSetting("end_map", not self:endMapOn())
                self.settings:flush()
            end,
        }
    end

    -- Settings > Map Sleep Screen.
    function Whereabouts:sleepMenu()
        local function set(name, value)
            self.settings:saveSetting(name, value)
            self.settings:flush()
        end
        local function map(id, text)
            return {
                text = text,
                radio = true,
                enabled_func = function() return self:sleepScreenOn() end,
                checked_func = function() return self:sleepMap() == id end,
                callback = function() set("sleep_map", id) end,
            }
        end
        local atlas = map("atlas", _("Show My Atlas"))
        atlas.separator = true
        return {
            {
                text = _("Use the Map as Sleep Screen"),
                help_text = _("When the device sleeps, show a map, with the cover, the chapter, a line from the book and how far you are. It never shows anything past your page, whatever Spoiler Guard says. A book with no places gets a plain map."),
                checked_func = function() return self:sleepScreenOn() end,
                callback = function() set("sleep_screen", not self:sleepScreenOn()) end,
                separator = true,
            },
            map("book", _("Show the Book's Map")),
            atlas,
            {
                text = _("Zoom In on the Story"),
                help_text = _("The book's map moves with the story: it shows the part of the world your chapter is in, and the latest place stands out. Off: all of the book's places so far."),
                enabled_func = function() return self:sleepScreenOn() and self:sleepMap() == "book" end,
                checked_func = function() return self:sleepCloseUp() end,
                callback = function() set("sleep_close_up", not self:sleepCloseUp()) end,
            },
            {
                text = _("Rotate Places in My Atlas"),
                help_text = _("Each time the device sleeps, My Atlas goes to another of its places, close up, and says which of your books it is in. Off: the whole world with all of them."),
                enabled_func = function() return self:sleepScreenOn() and self:sleepMap() == "atlas" end,
                checked_func = function() return self:sleepRotate() end,
                callback = function() set("sleep_rotate", not self:sleepRotate()) end,
            },
            {
                text = _("Show Quotes in My Atlas"),
                help_text = _("The place on the map comes with a quote from the book it is in. Off: only its name and the book. The quote from the book you are reading, at the bottom, always stays."),
                enabled_func = function() return self:sleepScreenOn() and self:sleepMap() == "atlas" and self:sleepRotate() end,
                checked_func = function() return self:sleepQuotes() end,
                callback = function() set("sleep_quotes", not self:sleepQuotes()) end,
                separator = true,
            },
            self:endMapItem(),
        }
    end

    -- Draws opts (see MapWidget) as a picture of its own, w by h. Also returns its zoom.
    function Whereabouts:mapPicture(w, h, opts)
        opts.still = { w = w, h = h }
        opts.source = opts.source or self.source
        opts.bold_labels = self.settings:isTrue("bold_names")
        opts.scale, opts.fade_switch = false, false
        local map = require("whereabouts/mapwidget"):new(opts)
        local bb, z = map.map_bb, map.z
        map.map_bb = nil
        map:free()
        return bb, z
    end

    -- The book's map in scope ("book" or "chapter"): model, source, or nil for the world map.
    function Whereabouts:stillModel(D, at, scope)
        local view = { kind = "book", at = at, page = "", scope = scope }
        view.map = self:pickMap(D, view)
        local picture = view.map ~= bookmap.WORLD and self:pictureSource(D, view.map, true) or nil
        if not picture then view.map = bookmap.WORLD end
        return self:bookModel(D, view), picture, view.map
    end

    -- How close to come to places: a town is seen from nearer than a country.
    local CLOSE = { country = 4, region = 5, water = 5 }
    local function close_zoom(pins)
        local z = 0
        for _i, pin in ipairs(pins) do z = math.max(z, CLOSE[pin.symbol] or 6) end
        return z
    end

    -- What to say about a place of the atlas: { name and country, a line of a book that
    -- names it (or false), that book and how many more }. Without a line, or with
    -- quotes turned off, the book that names it most.
    function Whereabouts:atlasCaption(pin)
        local country = pin.symbol ~= "country" and pin.place.country_name
        local name = pin.label .. (country and country ~= "" and country ~= pin.label and ", " .. country or "")
        local from = pin.books[1]
        local quotes = self:sleepQuotes()
        for _i, b in ipairs(pin.books) do
            if quotes and b.quote then from = b break end
        end
        local more, title = #pin.books - 1, from.title or "?"
        if more > 0 then title = T(N_("%2 and 1 more book", "%2 and %1 more books", more), more, title) end
        return { name, quotes and from.quote or false, title }
    end

    -- The box on the map: caption is a text or what atlasCaption gives.
    local function paint_caption(bb, caption, w, map_h, pad)
        local Blitbuffer = require("ffi/blitbuffer")
        local Font, TextWidget = require("ui/font"), require("ui/widget/textwidget")
        local Screen, room = Device.screen, w - 4 * pad
        if type(caption) == "string" then caption = { false, false, caption } end
        local parts, cw, ch = {}, 0, 0
        local function add(widget)
            local size = widget:getSize()
            parts[#parts + 1], cw, ch = { widget = widget, w = size.w, h = size.h }, math.max(cw, size.w), ch + size.h
        end
        if caption[1] then add(TextWidget:new{ text = caption[1], face = Font:getFace("cfont", 17), bold = true, max_width = room }) end
        if caption[2] then
            local face, text = Font:getFace("noto/NotoSans-Italic.ttf", 14), "“" .. caption[2] .. "”"
            local one = TextWidget:new{ text = text, face = face }
            if one:getSize().w <= room then add(one)
            else
                one:free()
                add(require("ui/widget/textboxwidget"):new{ text = text, face = face, width = room, alignment = "center",
                    line_height = 0.15 })
            end
        end
        add(TextWidget:new{ text = caption[3], face = Font:getFace("cfont", 15), max_width = room })
        local edge = Screen:scaleBySize(6)
        local bw, bh = cw + 2 * pad, ch + 2 * edge
        local bx, by = math.floor((w - bw) / 2), map_h - bh - pad
        -- The map shows through a little: white is laid over it, not put in its place.
        local card = Blitbuffer.new(bw, bh, bb:getType())
        card:blitFrom(bb, 0, 0, bx, by, bw, bh)
        card:paintRoundedRect(0, 0, bw, bh, Blitbuffer.COLOR_WHITE, edge)
        bb:addblitFrom(card, bx, by, 0, 0, bw, bh, SOLID)
        card:free()
        bb:paintBorder(bx, by, bw, bh, Screen:scaleBySize(1), Blitbuffer.COLOR_BLACK, edge)
        -- Text of more lines comes with a white ground of its own, so only its ink is put on.
        local ink, y = Blitbuffer.new(bw, ch, Blitbuffer.TYPE_BB8), 0
        ink:fill(Blitbuffer.COLOR_WHITE)
        for _i, p in ipairs(parts) do
            p.widget:paintTo(ink, math.floor((bw - p.w) / 2), y)
            p.widget:free()
            y = y + p.h
        end
        ink:invertRect(0, 0, bw, ch)
        bb:colorblitFrom(ink, bx, by + edge, 0, 0, bw, ch, Blitbuffer.COLOR_BLACK)
        ink:free()
    end

    -- Runs fn, which draws one of the book's maps. An open map keeps its own picture: a
    -- book has one in use at a time, and another would free it.
    function Whereabouts:keepPicture(fn, ...)
        local open, held = self.view and self.view.widget, self.picture
        self.picture_kept = open and held and open.source == held.source and held or nil
        local out = { pcall(fn, self, ...) }
        local kept = self.picture_kept
        self.picture_kept = nil
        if kept and self.picture ~= kept then
            self:dropPicture()
            self.picture = kept
        end
        if not out[1] then error(out[2], 0) end
        return out[2], out[3], out[4]
    end

    -- A picture of the map alone, w by h, or nil when there is no map to draw.
    -- Also returns the place the story was in last, and what to say on the map.
    function Whereabouts:stillMap(w, h) return self:keepPicture(self.drawStillMap, w, h) end

    function Whereabouts:drawStillMap(w, h)
        if not self:getPack(true) then return nil end
        local D = self:getBook()
        local at = self:at()
        at.guard = true -- a sleep screen may be seen at any time: never past the page
        -- Always these views, whatever Map Opens On says.
        local now, picture, map = self:stillModel(D, at, "chapter")
        local focus = now.focus or now.pins
        local latest = now.home and now.home.key
        if self:sleepMap() == "atlas" then
            local pins, n = self:atlasPins()
            if #pins > 0 and self:sleepRotate() then
                local turn = (self.settings:readSetting("sleep_turn") or 0) + 1
                self.settings:saveSetting("sleep_turn", turn)
                self.settings:flush()
                local pin = pins[collection.turn(turn, #pins)]
                local key, focus = pin.place.key, { pin }
                return self:mapPicture(w, h, { pins = pins, focus = focus, fit_zoom = close_zoom(focus),
                    first = key, stand_out = key }), latest, self:atlasCaption(pin)
            end
            if #pins > 0 then
                return self:mapPicture(w, h, { pins = pins }), latest, _("My Atlas") .. "  ·  " .. self:atlasSize(#pins, n)
            end
        end
        if self:sleepCloseUp() and #focus > 0 then
            -- The rest of the book's places are there too, where they are near.
            local all = bookmap.pins(D, self:addSymbols(D, viewmodel.book_map(D, viewmodel.on_map(at))), map)
            return self:mapPicture(w, h, { source = picture, wrap = not picture, pins = all, focus = focus,
                fit_zoom = close_zoom(focus), close_up = 1, first = latest, stand_out = latest,
                book_countries = now.countries }), latest
        end
        local model
        model, picture = self:stillModel(D, at, "book")
        return self:mapPicture(w, h, { source = picture, wrap = not picture, pins = model.pins, focus = model.focus or nil,
            fit_zoom = model.fit_zoom or nil, book_countries = model.countries }), latest
    end

    -- A line of the book the reader has read, that names the place with key, or else
    -- the last one that names any place. nil when the scan kept none.
    function Whereabouts:latestQuote(key)
        local at = self:at()
        at.guard = true
        local any
        local list = viewmodel.visible(self:getBook(), viewmodel.on_map(at))
        for i = #list, 1, -1 do
            local m = list[i]
            local ends = { ch = m.ch, off = m.quote_off or m.off }
            if type(m.quote) == "string" and m.quote ~= "" and not bookdata.before(at.pos, ends) then
                if m.key == key then return m.quote end
                any = any or m.quote
            end
        end
        return any
    end

    -- Which entry of the book's own table of contents the page is in, and how many
    -- entries there are; nil when the book has none.
    function Whereabouts:chapterNumber()
        local ui = self.ui
        local ok, at, of = pcall(function()
            local toc = ui.toc
            toc:fillToc()
            local n = #(toc.toc or {})
            local i = toc:getTocIndexByPage(ui:getCurrentPage())
            return i, n
        end)
        if not ok or not at or not of or at < 1 or of < 1 then return nil end
        return math.min(at, of), of
    end

    -- The whole sleep screen, portrait, as a picture for KOReader to show.
    function Whereabouts:sleepPicture()
        local Blitbuffer = require("ffi/blitbuffer")
        local Font = require("ui/font")
        local TextWidget = require("ui/widget/textwidget")
        local ProgressWidget = require("ui/widget/progresswidget")
        local Screen = Device.screen
        local w, h = Screen:getWidth(), Screen:getHeight()
        if w > h then w, h = h, w end -- KOReader turns the sleep screen upright
        local function map_height(strip) return h - math.floor(h * strip) end
        local quoted = self:getPack(true) and self:latestQuote()
        -- Which line of the book it is depends on the place, so there is room for one if there is any.
        local map_h = map_height(quoted and QUOTED or STRIP)
        local strip_h = h - map_h
        local map, latest, caption = self:stillMap(w, map_h)
        if not map then return nil end
        local quote = quoted and self:latestQuote(latest)
        local bb = Blitbuffer.new(w, h, Blitbuffer.TYPE_BB8)
        bb:fill(Blitbuffer.COLOR_WHITE)
        bb:blitFrom(map, 0, 0, 0, 0, w, map_h)
        map:free()

        local pad = Screen:scaleBySize(12)
        if caption then paint_caption(bb, caption, w, map_h, pad) end
        local line = Screen:scaleBySize(2)
        bb:paintRect(0, map_h, w, line, Blitbuffer.COLOR_BLACK)
        local x, top, inner = pad, map_h + line + pad, strip_h - line - 2 * pad

        -- The cover, as tall as the strip allows.
        local ui = self.ui
        local ok, cover = pcall(function() return ui.bookinfo:getCoverImage(ui.document) end)
        if ok and cover then
            local scale = math.min(inner / cover:getHeight(), (w / 4) / cover:getWidth())
            local cw, ch = math.floor(cover:getWidth() * scale), math.floor(cover:getHeight() * scale)
            local small = cover:scale(cw, ch)
            cover:free()
            bb:blitFrom(small, x, top + math.floor((inner - ch) / 2), 0, 0, cw, ch)
            bb:paintBorder(x, top + math.floor((inner - ch) / 2), cw, ch, Screen:scaleBySize(1), Blitbuffer.COLOR_BLACK)
            small:free()
            x = x + cw + pad
        end

        local text_w = w - x - pad
        local props = ui.doc_props or {}
        local title = props.display_title or props.title or ""
        local chapter = ""
        pcall(function() chapter = ui.toc:getTocTitleOfCurrentPage() or "" end)
        local page, pages
        pcall(function() page, pages = ui:getCurrentPage(), ui.document:getPageCount() end)
        local done = (page and pages and pages > 0) and math.min(1, page / pages) or nil

        local y = top
        y = y + text_at(bb, title, Font:getFace("tfont", 20), x, y, text_w, true)
        if chapter ~= "" then
            y = y + text_at(bb, chapter, Font:getFace("cfont", 17), x, y, text_w)
        end
        local bottom = top + inner
        if done then
            local bar_h = Screen:scaleBySize(8)
            local label = T(_("%1% read"), math.floor(done * 100 + 0.5))
            local at, of = self:chapterNumber()
            if at then label = T(_("Chapter %1 of %2"), at, of) .. "  ·  " .. label end
            local label_face = Font:getFace("ffont", 15)
            local bar_y = top + inner - bar_h
            local label_h = TextWidget:new{ text = label, face = label_face }
            local lh = label_h:getSize().h
            label_h:free()
            bottom = bar_y - lh - Screen:scaleBySize(2)
            text_at(bb, label, label_face, x, bottom, text_w)
            ProgressWidget:new{ width = text_w, height = bar_h, percentage = done, ticks = nil }:paintTo(bb, x, bar_y)
        end
        if quote then
            local gap = Screen:scaleBySize(4)
            local box = require("ui/widget/textboxwidget"):new{ text = "“" .. quote .. "”", width = text_w,
                face = Font:getFace("noto/NotoSans-Italic.ttf", 14), line_height = 0.15,
                height = math.max(1, bottom - y - 2 * gap), height_adjust = true, height_overflow_show_ellipsis = true }
            if box:getSize().h <= bottom - y then box:paintTo(bb, x, y + gap) end
            box:free()
        end
        return bb
    end

    -- With no book open the sleep screen is the last book's, as KOReader's cover is. When a
    -- book closes, what the picture needs from an open book is noted: no text of the book.
    function Whereabouts:sleepRemember()
        if not (self:sleepScreenOn() and self.ui and self.ui.document) then return end
        local ui, at, last = self.ui, self:at(), nil
        if not (ui.doc_settings and ui.doc_settings:isTrue("exclude_screensaver")) then
            local props = ui.doc_props or {}
            last = { file = ui.document.file, title = props.display_title or props.title,
                pos = at.pos, chapters = at.chapters }
            pcall(function() last.chapter = ui.toc:getTocTitleOfCurrentPage() end)
            pcall(function() last.page, last.pages = ui:getCurrentPage(), ui.document:getPageCount() end)
            last.number, last.numbers = self:chapterNumber()
        end
        self.settings:saveSetting("sleep_last", last)
        self.settings:flush()
    end

    -- The picture with no book open, or nil. bookinfo: KOReader's, for the cover.
    function M.resting(settings, bookinfo)
        local last = settings:readSetting("sleep_last")
        if type(last) ~= "table" or type(last.file) ~= "string" then return nil end
        local there = lfs.attributes(last.file, "mode") == "file"
        local file = there and last.file or nil
        local doc = file and { file = file, getPageCount = function() return last.pages end }
        local wb = Whereabouts:extend{
            settings = settings,
            ui = {
                document = doc,
                doc_props = { display_title = last.title },
                bookinfo = { getCoverImage = function() return bookinfo and bookinfo:getCoverImage(nil, file) end },
                toc = { getTocTitleOfCurrentPage = function() return last.chapter end },
                getCurrentPage = function() return last.page end,
            },
            at = function() return { pos = last.pos, guard = true, chapters = last.chapters, offline = true } end,
            chapterNumber = function() return last.number, last.numbers end,
            bookProblem = function() end, -- it is told when the book is opened
            bookFileContent = function(_self, path)
                local ok, data = pcall(function()
                    local book = require("document/documentregistry"):openDocument(file)
                    local got = book and (not book.loadDocument or book:loadDocument(false))
                        and book.getDocumentFileContent and book:getDocumentFileContent(path)
                    if book then book:close() end
                    return got
                end)
                return ok and type(data) == "string" and data or nil
            end,
        }
        local ok, bb = pcall(function()
            if there then return wb:sleepPicture() end
            -- The book is gone: only My Atlas has something to show.
            if wb:sleepMap() ~= "atlas" or not next(wb:atlasBooks()) then return nil end
            local w, h = Device.screen:getWidth(), Device.screen:getHeight()
            if w > h then w, h = h, w end
            local map, _latest, caption = wb:stillMap(w, h)
            if map and caption then paint_caption(map, caption, w, h, Device.screen:scaleBySize(12)) end
            return map
        end)
        pcall(wb.dropPicture, wb)
        bookmap.skip = {}
        pcall(wb.closePack, wb)
        if not ok then error(bb, 0) end
        return bb
    end

    -- KOReader's sleep screen, with the map in place of the cover when it is on.
    local found, Screensaver = pcall(require, "ui/screensaver")
    if found and type(Screensaver) == "table" and Screensaver.setup and not Screensaver.whereabouts_setup then
        Screensaver.whereabouts_setup = Screensaver.setup
        Screensaver.setup = function(ss, event, event_message)
            Screensaver.whereabouts_setup(ss, event, event_message)
            if event then return end -- poweroff or reboot: KOReader's own
            local ui = require("apps/reader/readerui").instance
            local wb = ui and ui.whereabouts
            local ok, bb
            if ui and ui.document then
                if not (wb and wb.sleepScreenOn and wb:sleepScreenOn()) then return end
                if ui.doc_settings and ui.doc_settings:isTrue("exclude_screensaver") then return end
                ok, bb = pcall(wb.sleepPicture, wb)
            else
                if G_reader_settings:isTrue("screensaver_hide_cover_in_filemanager") then return end
                ok, bb = pcall(function()
                    local settings = M.saved()
                    return settings:isTrue("sleep_screen") and M.resting(settings, ss.ui and ss.ui.bookinfo) or nil
                end)
            end
            if not ok then logger.warn("Whereabouts: no map sleep screen:", bb) end
            if ok and bb then
                if ss.image then ss.image:free() end
                ss.screensaver_type = "cover"
                ss.image, ss.image_file = bb, nil
            end
        end
    end
end

return M
