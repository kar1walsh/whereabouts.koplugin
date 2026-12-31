-- The map of a whole book as a picture (a mixin on Whereabouts). Device-only
-- (KOReader UI modules).
--
-- It comes up by itself once, when the reader gets to the end of a scanned book, unless
-- Endpaper Map is off in Settings > Map Sleep Screen. It is saved as a PNG on the
-- device; nothing is sent.
local DataStorage = require("datastorage")
local Device = require("device")
local UIManager = require("ui/uimanager")
local logger = require("logger")
local util = require("util")
local T = require("ffi/util").template
local _ = require("gettext")
local N_ = _.ngettext

local geo = require("whereabouts/geo")
local viewmodel = require("whereabouts/viewmodel")

local FOLDER = "/whereabouts_maps"
local ROWS, MOST = 5, 12 -- of places below the map, in two columns: always room for, at most

local M = {}

-- KOReader's picture viewer, for the whole screen. KOReader stops with an error when one
-- is closed, or covered by the sleep screen, before it was drawn: it does not know yet
-- where it is. So it is told.
function M.viewer(o)
    o.fullscreen = true
    local viewer = require("ui/widget/imageviewer"):new(o)
    local frame = viewer.main_frame
    if frame and not frame.dimen then
        frame.dimen = require("ui/geometry"):new{ x = 0, y = 0, w = Device.screen:getWidth(), h = Device.screen:getHeight() }
    end
    return viewer
end

-- A file name for a book's title.
function M.file_name(title)
    title = title:gsub("[%c/\\:*?\"<>|]", " "):gsub("%s+", " "):gsub("^[%s%.]+", ""):gsub("%s+$", "")
    if #title > 80 then
        local cut = 80
        while (title:byte(cut + 1) or 0) >= 0x80 and title:byte(cut + 1) < 0xC0 do cut = cut - 1 end -- whole letters only
        title = title:sub(1, cut):gsub("%s+$", "")
    end
    return (title ~= "" and title or "Book") .. ".png"
end

-- The most mentioned of pins, at most n.
function M.most_mentioned(pins, n)
    local list, out = {}, {}
    for i, pin in ipairs(pins) do list[i] = pin end
    table.sort(list, function(a, b)
        if (a.count or 0) ~= (b.count or 0) then return (a.count or 0) > (b.count or 0) end
        return (a.label or "") < (b.label or "")
    end)
    for i = 1, math.min(n, #list) do out[i] = list[i] end
    return out
end

function M.install(Whereabouts)

    -- The picture, or nil when there is no place to show. at: see Whereabouts:at.
    function Whereabouts:posterPicture(at) return self:keepPicture(self.drawPoster, at) end

    function Whereabouts:drawPoster(at)
        if not self:getPack(true) then return nil end
        local Blitbuffer = require("ffi/blitbuffer")
        local Font = require("ui/font")
        local TextWidget = require("ui/widget/textwidget")
        local Screen = Device.screen
        local D = self:getBook()
        local model, picture = self:stillModel(D, at, "book")
        if #model.pins == 0 then return nil end
        local w, h = Screen:getWidth(), Screen:getHeight()
        if w > h then w, h = h, w end
        local pad = Screen:scaleBySize(16)
        local bb = Blitbuffer.new(w, h, Blitbuffer.TYPE_BB8)
        bb:fill(Blitbuffer.COLOR_WHITE)

        -- One line of text in the box from x, room wide; returns its height.
        local function line(text, face, size, x, y, room, align, bold)
            local tw = TextWidget:new{ text = text, face = Font:getFace(face, size), bold = bold, max_width = room }
            local s = tw:getSize()
            tw:paintTo(bb, align == "center" and x + math.floor((room - s.w) / 2) or align == "right" and x + room - s.w or x, y)
            tw:free()
            return s.h
        end

        local props = self.ui.doc_props or {}
        local title = props.display_title or props.title or ""
        local authors = type(props.authors) == "string" and props.authors:gsub("\n", ", ") or ""
        local inner, y = w - 2 * pad, pad
        -- A long title goes without its subtitle.
        local tw = TextWidget:new{ text = title, face = Font:getFace("tfont", 26), bold = true, max_width = inner }
        if tw:isTruncated() then title = title:match("^(.-): ") or title end
        tw:free()
        y = y + line(title, "tfont", 26, pad, y, inner, "center", true)
        if authors ~= "" then y = y + line(authors, "cfont", 17, pad, y, inner, "center") end
        y = y + math.floor(pad / 2)

        -- Below the map: how many places, and those named most.
        local row_h = Screen:scaleBySize(24)
        local count_h = Screen:scaleBySize(40)
        local map_h = h - y - count_h - ROWS * row_h - pad
        if picture then map_h = math.min(map_h, math.floor(w * picture.h / picture.w)) end
        local places = viewmodel.book_map(D, viewmodel.on_map(at))
        local function draw()
            return self:mapPicture(w, map_h, { source = picture, wrap = not picture, pins = model.pins,
                book_countries = model.countries })
        end
        local map, z = draw()
        -- The whole world: without the empty paper above it and most of Antarctica.
        local world = geo.TILE * 2 ^ z
        if not picture and world <= map_h then
            map:free()
            map_h = math.floor(world * 0.75)
            map = draw()
        end
        bb:blitFrom(map, 0, y, 0, 0, w, map_h)
        map:free()
        local rows = math.min(MOST, math.floor((h - y - map_h - count_h - pad) / row_h))
        local top = M.most_mentioned(model.pins, 2 * rows)
        rows = math.ceil(#top / 2)
        local edge = Screen:scaleBySize(1)
        bb:paintRect(0, y, w, edge, Blitbuffer.COLOR_BLACK)
        bb:paintRect(0, y + map_h - edge, w, edge, Blitbuffer.COLOR_BLACK)
        y = y + map_h + math.floor(pad / 2)
        y = y + line(T(N_("%1 Place", "%1 Places", #places), #places), "cfont", 18, pad, y, inner, "center", true)
        y = y + Screen:scaleBySize(4)

        local column = math.floor((inner - 2 * pad) / 2)
        for i, pin in ipairs(top) do
            local x = i <= rows and pad or pad + column + 2 * pad
            local ry = y + (i <= rows and i - 1 or i - rows - 1) * row_h
            local number = Screen:scaleBySize(40)
            line(pin.label or pin.place.name, "cfont", 15, x, ry, column - number)
            line(tostring(pin.count or 0), "cfont", 15, x + column - number, ry, number, "right")
        end
        return bb
    end

    -- Makes the picture, saves it and shows it. false when there is nothing to show.
    function Whereabouts:showPoster()
        local at = self:at()
        at.guard = false -- the reader has finished the book
        local ok, bb = pcall(self.posterPicture, self, at)
        if not ok then
            logger.warn("Whereabouts: no picture of the book's map:", bb)
            bb = nil
        end
        if not bb then return false end
        local props = self.ui.doc_props or {}
        local title = props.display_title or props.title or self.ui.document.file:match("([^/]+)%.%w+$") or ""
        local dir = DataStorage:getFullDataDir() .. FOLDER
        local path = dir .. "/" .. M.file_name(title)
        local saved = pcall(function()
            util.makePath(dir)
            assert(bb:writePNG(path) ~= false)
        end) and util.fileExists(path)
        local viewer = M.viewer{
            image = bb,
            title_text = saved and T(_("Saved in %1"), "koreader" .. FOLDER) or _("The picture could not be saved."),
        }
        UIManager:show(viewer, "full")
        return true
    end

    -- KOReader's own window for the end of a book comes first; the map goes over it, once a
    -- book. That it was shown is KOReader's to keep with the book: another device that the
    -- book's places are synced to shows its own.
    function Whereabouts:onEndOfBook()
        local D, saved = self:getBook(), self.ui.doc_settings
        if not self:endMapOn() or not saved or saved:isTrue("whereabouts_end_map") or not D.mentions[1] then return end
        UIManager:scheduleIn(0.3, function()
            -- Another book, or the file browser, may have been opened instead.
            if not self.ui.document or self.book ~= D then return end
            if Device.screen_saver_mode then return end -- asleep already: the next time the end is reached
            if self:showPoster() then saved:saveSetting("whereabouts_end_map", true) end
        end)
    end
end

return M
