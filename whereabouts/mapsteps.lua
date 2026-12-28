-- The card at the bottom of the map in Page view when the page names more than one
-- place: an arrow each side goes to the one before or after. Device-only.
local Blitbuffer = require("ffi/blitbuffer")
local Device = require("device")
local Font = require("ui/font")
local TextWidget = require("ui/widget/textwidget")
local Screen = Device.screen
local T = require("ffi/util").template
local icons = require("whereabouts/mapbar").icons
local _ = require("gettext")

local mapsteps = {}

-- Paints it in a map w by map_h, margin from its bottom edge. i: the place shown. Returns where it is.
function mapsteps.paint(bb, steps, i, w, map_h, margin)
    local bw = math.min(w - 2 * margin, Screen:scaleBySize(320))
    local bh = Screen:scaleBySize(52)
    local bx, by = math.floor((w - bw) / 2), map_h - bh - margin
    local line, r = Screen:scaleBySize(1), Screen:scaleBySize(14)
    bb:paintRoundedRect(bx, by, bw, bh, Blitbuffer.COLOR_BLACK, r)
    bb:paintRoundedRect(bx + line, by + line, bw - 2 * line, bh - 2 * line, Blitbuffer.COLOR_WHITE, r - line)
    local arrow_w, mid = Screen:scaleBySize(56), by + math.floor(bh / 2)
    local size, thick = Screen:scaleBySize(9), Screen:scaleBySize(2)
    icons.back(bb, bx + math.floor(arrow_w / 2), mid, size, thick, Blitbuffer.COLOR_BLACK)
    icons.forward(bb, bx + bw - math.floor(arrow_w / 2), mid, size, thick, Blitbuffer.COLOR_BLACK)
    local pin = steps[i]
    local top = TextWidget:new{ face = Font:getFace("cfont", 17), bold = true, max_width = bw - 2 * arrow_w,
        text = pin.label or pin.place.name }
    local under = TextWidget:new{ face = Font:getFace("cfont", 13), max_width = bw - 2 * arrow_w,
        text = T(_("%1 of %2 on this page"), i, #steps) }
    local th, uh = top:getSize().h, under:getSize().h
    local y = by + math.floor((bh - th - uh) / 2)
    top:paintTo(bb, bx + math.floor((bw - top:getSize().w) / 2), y)
    under:paintTo(bb, bx + math.floor((bw - under:getSize().w) / 2), y + th)
    top:free()
    under:free()
    return { x = bx, y = by, w = bw, h = bh, arrow_w = arrow_w }
end

return mapsteps
