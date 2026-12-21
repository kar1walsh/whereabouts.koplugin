-- The list of places, over the whole screen: a page of rows, each with its
-- symbol, where it is and how often it is mentioned, above the same bar as the map's.
-- PlaceList:new{ title =, rows = (listing.rows), by_kind =, page =,
--                scopes = the filter under the title (views of MapBar) or nil,
--                no_story = true: without In Story Order,
--                none = said when there are no rows,
--                heading = fn(group id), where = fn(pin),
--                on_tap = fn(pin), on_hold = fn(pin), on_kind = fn(by_kind),
--                on_page = fn(page), on_close = fn() }
-- Device-only, like mapwidget.lua.
local Blitbuffer = require("ffi/blitbuffer")
local Device = require("device")
local Font = require("ui/font")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local InputContainer = require("ui/widget/container/inputcontainer")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local Screen = Device.screen
local T = require("ffi/util").template
local _ = require("gettext")

local MapBar = require("whereabouts/mapbar")
local listing = require("whereabouts/listing")
local mapsymbols = require("whereabouts/mapsymbols")
local symbols = require("whereabouts/symbols")

local BLACK, WHITE, GREY = Blitbuffer.COLOR_BLACK, Blitbuffer.COLOR_WHITE, Blitbuffer.COLOR_DARK_GRAY

local PlaceList = InputContainer:extend{
    rows = nil,
    page = 1,
    by_kind = false,
    covers_fullscreen = true,
}

function PlaceList:init()
    self.w, self.h = Screen:getWidth(), Screen:getHeight()
    self.dimen = Geom:new{ x = 0, y = 0, w = self.w, h = self.h }
    self.bar_h, self.head_h = Screen:scaleBySize(60), Screen:scaleBySize(50)
    self.filter_h = Screen:scaleBySize(54)
    self.row_h, self.group_h = Screen:scaleBySize(52), Screen:scaleBySize(38)
    self.pad = Screen:scaleBySize(16)
    self.ges_events = {
        Tap = { GestureRange:new{ ges = "tap", range = self.dimen } },
        Hold = { GestureRange:new{ ges = "hold", range = self.dimen } },
        Swipe = { GestureRange:new{ ges = "swipe", range = self.dimen } },
    }
    if Device:hasKeys() then
        self.key_events = {
            Close = { { Device.input.group.Back } },
            NextPage = { { Device.input.group.PgFwd } },
            PrevPage = { { Device.input.group.PgBack } },
        }
    end
    self:_layout()
end

function PlaceList:_layout()
    self.top = self.head_h + (self.scopes and self.filter_h or 0)
    self.pages = listing.pages(self.rows, self.h - self.top - self.bar_h, self.row_h, self.group_h)
    self.page = math.max(1, math.min(self.page or 1, #self.pages))
    local function kind(text, by_kind)
        return { text = text, current = self.by_kind == by_kind, callback = function() self.on_kind(by_kind) end }
    end
    local views = { kind(_("A–Z"), false), kind(_("By Kind"), true) }
    if not self.no_story then views[3] = kind(_("In Story Order"), "story") end
    self.bar = MapBar:new{
        width = self.w, height = self.bar_h, y = self.h - self.bar_h,
        views = views,
        left = { { icon = "back", off = self.page <= 1, callback = function() self:onPrevPage() end } },
        right = { { icon = "forward", off = self.page >= #self.pages, callback = function() self:onNextPage() end } },
    }
    self.filter = self.scopes and MapBar:new{
        width = self.w - 2 * self.pad, height = self.filter_h, y = self.head_h, views = self.scopes,
        wide = #(self.scopes or {}) > 3,
    }
    self[1], self[2] = self.bar, self.filter
end

-- fields: rows, and by_kind, scopes, none, page when they change.
function PlaceList:update(fields)
    for name, value in pairs(fields) do self[name] = value end
    self:_layout()
    UIManager:setDirty(self, "ui")
end

-- Text with its middle at y, from x, or ending there with right. Returns its width.
local function text(bb, s, size, x, y, max_w, opts)
    opts = opts or {}
    local tw = TextWidget:new{ text = s, face = Font:getFace("cfont", size), bold = opts.bold,
        fgcolor = opts.grey and GREY or BLACK, max_width = max_w }
    local box = tw:getSize()
    tw:paintTo(bb, opts.right and x - box.w or x, y - math.floor(box.h / 2))
    tw:free()
    return box.w
end

function PlaceList:_row(bb, row, x, y)
    local line, pad = Screen:scaleBySize(1), self.pad
    if row.group then
        text(bb, self.heading(row.group), 16, x + pad, y + math.floor(self.group_h * 0.58), self.w - 2 * pad, { bold = true })
        bb:paintRect(x + pad, y + self.group_h - line, self.w - 2 * pad, line, BLACK)
        return
    end
    local pin, r = row.pin, Screen:scaleBySize(6)
    local mid, from = y + math.floor(self.row_h / 2), x + pad + 5 * r
    if not symbols.AREA[pin.symbol] then
        mapsymbols.draw(bb, pin.symbol, x + pad + math.floor(1.5 * r), mid, r, 0, pin.place.approximate)
    end
    local to = x + self.w - pad
    if (pin.count or 0) > 0 then to = to - text(bb, tostring(pin.count), 16, to, mid, self.w, { right = true }) - pad end
    local where = self.where(pin)
    local name_y = where == "" and mid or y + math.floor(self.row_h * 0.34)
    -- A long name is cut, not the word after it.
    local room = pin.hidden and math.floor((to - from) * 0.7) or to - from
    local name_w = text(bb, pin.label, 20, from, name_y, room)
    if pin.hidden then text(bb, _("(Hidden)"), 16, from + name_w + r, name_y, to - from - name_w - r) end
    if where ~= "" then
        text(bb, where, 14, from, y + math.floor(self.row_h * 0.75), to - from)
    end
    bb:paintRect(from, y + self.row_h - line, x + self.w - pad - from, line, Blitbuffer.COLOR_LIGHT_GRAY)
end

function PlaceList:paintTo(bb, x, y)
    self.dimen.x, self.dimen.y = x, y
    bb:paintRect(x, y, self.w, self.h, WHITE)
    local mid, line = y + math.floor(self.head_h / 2), Screen:scaleBySize(1)
    MapBar.icons.cross(bb, x + self.w - math.floor(self.head_h / 2), mid, Screen:scaleBySize(9), Screen:scaleBySize(2))
    local to = x + self.w - self.head_h - self.pad
    if #self.pages > 1 then
        to = to - text(bb, T(_("%1 of %2"), self.page, #self.pages), 16, to, mid, self.w, { right = true }) - self.pad
    end
    text(bb, self.title, 20, x + self.pad, mid, to - x - self.pad, { bold = true })
    bb:paintRect(x, y + self.head_h - line, self.w, line, BLACK)
    if self.filter then self.filter:paintTo(bb, x + self.pad, y + self.head_h) end
    local top = y + self.top
    if not self.rows[1] and self.none then
        text(bb, self.none, 20, x + self.pad, top + self.row_h, self.w - 2 * self.pad)
    end
    for _i, row in ipairs(self.pages[self.page] or {}) do
        self:_row(bb, row, x, top)
        top = top + (row.group and self.group_h or self.row_h)
    end
    self.bar:paintTo(bb, x, y + self.h - self.bar_h)
end

function PlaceList:_pinAt(pos)
    local top = self.dimen.y + self.top
    for _i, row in ipairs(self.pages[self.page] or {}) do
        local h = row.group and self.group_h or self.row_h
        if pos.y >= top and pos.y < top + h then return row.pin end
        top = top + h
    end
end

function PlaceList:_turn(by)
    local page = math.max(1, math.min(#self.pages, self.page + by))
    if page ~= self.page then
        self.on_page(page)
        self:update{ page = page }
    end
    return true
end

function PlaceList:onNextPage() return self:_turn(1) end
function PlaceList:onPrevPage() return self:_turn(-1) end

function PlaceList:onTap(_, ges)
    if ges.pos.y < self.dimen.y + self.head_h then
        if ges.pos.x > self.dimen.x + self.w - 2 * self.head_h then self:onClose() end
        return true
    end
    local pin = self:_pinAt(ges.pos)
    if pin then self.on_tap(pin) end
    return true
end

function PlaceList:onHold(_, ges)
    local pin = self:_pinAt(ges.pos)
    if pin then self.on_hold(pin) end
    return true
end

function PlaceList:onSwipe(_, ges)
    if ges.direction == "west" or ges.direction == "north" then return self:_turn(1) end
    if ges.direction == "east" or ges.direction == "south" then return self:_turn(-1) end
    return true
end

-- The screen was turned: see MapWidget:onSetRotationMode.
function PlaceList:onSetRotationMode()
    UIManager:nextTick(function()
        if self.closed or (Screen:getWidth() == self.w and Screen:getHeight() == self.h) then return end
        self:init()
        UIManager:setDirty(self, "full")
    end)
end
PlaceList.onScreenResize = PlaceList.onSetRotationMode

function PlaceList:onShow()
    UIManager:setDirty(self, "full")
    return true
end

function PlaceList:onClose()
    UIManager:close(self, "full")
    return true
end

function PlaceList:onCloseWidget()
    self.closed = true
    if self.on_close then self.on_close() end
end

return PlaceList
