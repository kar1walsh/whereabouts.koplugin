-- Map Sleep Screen (a mixin on Whereabouts). Device-only (KOReader UI modules).
--
-- When the reader turns it on, the sleep screen is the book's map: its places up
-- to the page being read, always as Spoiler Guard would show them, with a strip
-- below of the cover, the title, the chapter and how far the reader is. A book
-- with no places gets a plain map. Nothing is sent anywhere.
--
-- KOReader has no way for a plugin to add a kind of sleep screen, so this wraps
-- Screensaver:setup. When the setting is on and a book is open, it hands
-- KOReader a picture as if it were the book's cover; KOReader then shows it with
-- its own turning, refreshing and unlocking. On a poweroff or reboot screen, for
-- a book excluded from sleep screens, or if anything fails, KOReader's own sleep
-- screen is left as it is.
local Device = require("device")
local logger = require("logger")
local T = require("ffi/util").template
local _ = require("gettext")

local bookmap = require("whereabouts/bookmap")

local STRIP = 0.15 -- share of the screen's height for the cover, title, chapter and progress

local M = {}

-- Paints text at x, y no wider than w; returns its height.
local function text_at(bb, text, face, x, y, w, bold)
    local tw = require("ui/widget/textwidget"):new{ text = text, face = face, bold = bold, max_width = w }
    local h = tw:getSize().h
    tw:paintTo(bb, x, y)
    tw:free()
    return h
end

function M.install(Whereabouts)

    function Whereabouts:sleepScreenOn()
        return self.settings:isTrue("sleep_screen")
    end

    -- A picture of the map alone, w by h, or nil when there is no map to draw.
    function Whereabouts:stillMap(w, h)
        if not self:getPack(true) then return nil end
        local D = self:getBook()
        local at = self:at()
        at.guard = true -- a sleep screen may be seen at any time: never past the page
        -- Always the Book view, whatever Map Opens On says.
        local view = { kind = "book", at = at, page = "", scope = "book" }
        view.map = self:pickMap(D, view)
        local picture = view.map ~= bookmap.WORLD and self:pictureSource(D, view.map, true) or nil
        if not picture then view.map = bookmap.WORLD end
        local model = self:bookModel(D, view)
        local MapWidget = require("whereabouts/mapwidget")
        local map = MapWidget:new{
            still = { w = w, h = h },
            source = picture or self.source,
            wrap = not picture,
            pins = model.pins,
            focus = model.focus or nil,
            fit_zoom = model.fit_zoom or nil,
            bold_labels = self.settings:isTrue("bold_names"),
            scale = false,
            fade_switch = false,
        }
        local bb = map.map_bb
        map.map_bb = nil
        map:free()
        return bb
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
        local strip_h = math.floor(h * STRIP)
        local map_h = h - strip_h
        local map = self:stillMap(w, map_h)
        if not map then return nil end
        local bb = Blitbuffer.new(w, h, Blitbuffer.TYPE_BB8)
        bb:fill(Blitbuffer.COLOR_WHITE)
        bb:blitFrom(map, 0, 0, 0, 0, w, map_h)
        map:free()

        local pad = Screen:scaleBySize(12)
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
            text_at(bb, label, label_face, x, bar_y - lh - Screen:scaleBySize(2), text_w)
            ProgressWidget:new{ width = text_w, height = bar_h, percentage = done, ticks = nil }:paintTo(bb, x, bar_y)
        end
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
            if not (wb and wb.sleepScreenOn and wb:sleepScreenOn() and ui.document) then return end
            if ui.doc_settings and ui.doc_settings:isTrue("exclude_screensaver") then return end
            local ok, bb = pcall(wb.sleepPicture, wb)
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
