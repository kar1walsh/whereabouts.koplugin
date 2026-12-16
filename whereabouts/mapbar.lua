-- The bar under the map and the list: buttons at either end, and the views in
-- one rounded switch between them. Every button keeps its place.
-- MapBar:new{ width =, height =, y = (its place on the screen),
--             views = { { text =, current =, empty =, callback = }, ... } or nil,
--             above = function(pos) for a tap between the top of the bar and the switch: true if it
--                 was for what is above the bar, or nil,
--             title = shown in place of the switch when there are no views,
--             left, right = { { icon = (one of MapBar.icons), off = greyed, callback = }, ... } }
-- Device-only, like mapwidget.lua.
local Blitbuffer = require("ffi/blitbuffer")
local Device = require("device")
local Font = require("ui/font")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local InputContainer = require("ui/widget/container/inputcontainer")
local TextWidget = require("ui/widget/textwidget")
local Screen = Device.screen

local BLACK, WHITE, GREY = Blitbuffer.COLOR_BLACK, Blitbuffer.COLOR_WHITE, Blitbuffer.COLOR_DARK_GRAY
local SWITCH_H = 0.7 -- of the height
local MAX_TOOL = 1 / 8 -- of the width; the switch has at least the half in the middle

-- Icons, centred on (x, y): r is half their size, w the width of a line.
local icons = {}

function icons.minus(bb, x, y, r, w, colour)
    bb:paintRect(x - r, y - math.floor(w / 2), 2 * r, w, colour or BLACK)
end

-- Three lines, each after a dot.
function icons.list(bb, x, y, r, w)
    for i = -1, 1 do
        local top = y + math.floor(i * r * 0.75) - math.floor(w / 2)
        bb:paintRect(x - r, top, w, w, BLACK)
        bb:paintRect(x - r + 3 * w, top, 2 * r - 3 * w, w, BLACK)
    end
end

-- way: -1 points left, 1 right.
local function arrow(bb, x, y, r, w, colour, way)
    local half = math.floor(w * 0.7)
    for i = 0, r do
        local px = x + way * (math.floor(r / 2) - i) - half
        bb:paintRect(px, y + i, 2 * half, 1, colour or BLACK)
        bb:paintRect(px, y - i, 2 * half, 1, colour or BLACK)
    end
end

function icons.back(bb, x, y, r, w, colour) arrow(bb, x, y, r, w, colour, -1) end
function icons.forward(bb, x, y, r, w, colour) arrow(bb, x, y, r, w, colour, 1) end

function icons.plus(bb, x, y, r, w)
    icons.minus(bb, x, y, r, w)
    bb:paintRect(x - math.floor(w / 2), y - r, w, 2 * r, BLACK)
end

function icons.target(bb, x, y, r, w)
    local ring = math.floor(r * 0.7)
    icons.plus(bb, x, y, r + math.floor(w / 2), w)
    bb:paintCircle(x, y, ring, WHITE)
    bb:paintCircle(x, y, ring, BLACK, w)
    bb:paintCircle(x, y, w, BLACK)
end

-- A folded map: three panels side by side, the middle one lower.
function icons.maps(bb, x, y, r, w)
    local third = math.floor(2 * r / 3)
    for i = 0, 2 do
        local left, drop = x - r + i * third, i == 1 and math.floor(r / 4) or 0
        local top, h = y - r + drop, 2 * r - math.floor(r / 4)
        bb:paintRect(left, top, third, w, BLACK)
        bb:paintRect(left, top + h - w, third, w, BLACK)
        bb:paintRect(left, top, w, h, BLACK)
    end
    bb:paintRect(x + r - w, y - r, w, 2 * r - math.floor(r / 4), BLACK)
end

function icons.cross(bb, x, y, r, w)
    r = math.floor(r * 0.8)
    local half = math.floor(w * 0.7)
    for i = -r, r do
        bb:paintRect(x + i - half, y + i, 2 * half, 1, BLACK)
        bb:paintRect(x + i - half, y - i, 2 * half, 1, BLACK)
    end
end

local MapBar = InputContainer:extend{
    width = nil,
    height = nil,
    y = 0,
    views = nil,
    title = nil,
    above = nil,
    left = {},
    right = {},
    icons = icons,
}

-- Where Page/Chapter/Book goes, as fractions of the bar's width, and the
-- width of one button: centred, clear of the buttons on both sides.
function MapBar.span(n_left, n_right)
    local most = math.max(1, n_left, n_right)
    local tool = math.min(MAX_TOOL, 0.25 / most)
    local side = most * tool
    return side, 1 - side, tool
end

function MapBar:init()
    self.dimen = Geom:new{ x = 0, y = self.y, w = self.width, h = self.height }
    -- Not "Tap": the map's own taps pass through here first.
    self.ges_events = { TapMapBar = { GestureRange:new{ ges = "tap", range = self.dimen } } }
    -- Each part takes the full height of the bar, so none is hard to hit.
    self.parts = {}
    local function part(from, to, fields)
        fields.x, fields.w = math.floor(from * self.width), math.floor((to - from) * self.width)
        self.parts[#self.parts + 1] = fields
    end
    local from_view, to_view = MapBar.span(#self.left, #self.right)
    -- Each side's buttons share its space evenly, so neither side has a gap.
    local left_w, right_w = from_view / math.max(1, #self.left), from_view / math.max(1, #self.right)
    for i, b in ipairs(self.left) do
        part((i - 1) * left_w, i * left_w, { icon = icons[b.icon], off = b.off, callback = not b.off and b.callback or nil })
    end
    for i, b in ipairs(self.right) do
        local from = to_view + (i - 1) * right_w
        part(from, from + right_w, { icon = icons[b.icon], off = b.off, callback = not b.off and b.callback or nil })
    end
    self.from, self.to = from_view, to_view
    local views = self.views or {}
    local each = (self.to - self.from) / math.max(#views, 1)
    for i, view in ipairs(views) do
        local from = self.from + (i - 1) * each
        part(from, from + each, { view = view, callback = not (view.current or view.empty) and view.callback or nil })
    end
end

function MapBar:getSize()
    return Geom:new{ w = self.width, h = self.height }
end

local function paintText(bb, text, size, bold, colour, x, w, mid)
    local tw = TextWidget:new{
        text = text, face = Font:getFace("cfont", size), bold = bold, fgcolor = colour,
        max_width = w - 2 * Screen:scaleBySize(6),
    }
    local box = tw:getSize()
    tw:paintTo(bb, x + math.floor((w - box.w) / 2), mid - math.floor(box.h / 2))
    tw:free()
end

function MapBar:paintTo(bb, x, y)
    self.dimen.x, self.dimen.y = x, y
    local line = Screen:scaleBySize(1)
    bb:paintRect(x, y, self.width, self.height, WHITE)
    local mid = y + math.floor(self.height / 2)

    local left, w = x + math.floor(self.from * self.width), math.floor((self.to - self.from) * self.width)
    local h = math.floor(self.height * SWITCH_H)
    local top, r = mid - math.floor(h / 2), math.floor(h / 2)
    if self.views then
        bb:paintRoundedRect(left, top, w, h, BLACK, r)
        bb:paintRoundedRect(left + line, top + line, w - 2 * line, h - 2 * line, WHITE, r - line)
    elseif self.title and self.title ~= "" then
        paintText(bb, self.title, 18, true, BLACK, left, w, mid)
    end
    for _i, p in ipairs(self.parts) do
        local px = x + p.x
        if p.icon then
            p.icon(bb, px + math.floor(p.w / 2), mid, Screen:scaleBySize(9), Screen:scaleBySize(2), p.off and GREY or BLACK)
        else
            local current = p.view.current
            if current then bb:paintRoundedRect(px, top, p.w, h, BLACK, r) end
            paintText(bb, p.view.text, 17, current, current and WHITE or p.view.empty and GREY or BLACK, px, p.w, mid)
        end
    end
end

function MapBar:onTapMapBar(_, ges)
    local x = ges.pos.x - self.dimen.x
    if self.above and ges.pos.y < self.dimen.y + self.height * (1 - SWITCH_H) / 2 and self.above(ges.pos) then return true end
    for _i, p in ipairs(self.parts) do
        if x >= p.x and x < p.x + p.w then
            if p.callback then p.callback() end
            break
        end
    end
    return true
end

return MapBar
