-- Full-screen offline map: tiles from tilesource, pins from viewmodel, and a bar of buttons (mapbar.lua).
-- MapWidget:new{ source = T, pins = {...}, center = {lon, lat}, zoom = z, title = string,
--                views = { { text = s, current = bool, callback = fn }, ... }, focus = {...},
--                home = { lon =, lat = }, fit_zoom = z,
--                on_pin_tap = fn(pin), on_hold = fn(lon, lat), on_close = fn, wrap = bool }
-- wrap false: the map is a book's map picture (pictiles.lua), not repeated sideways.
-- With center nil the view fits the pins of focus, or all of them without it, no
-- closer than fit_zoom. The + button goes to home, until the reader moves the map.
-- views: the switch in the bar. With views there is no title,
-- without them in the bar.
-- scale: false for none.
-- MapWidget:update{ pins, title, views, focus, home, fit_zoom, refit } replaces the given fields and re-renders,
-- refitting when refit is true (false removes a field).
-- Device-only (KOReader UI modules); the specs only check that this file parses.
local Blitbuffer = require("ffi/blitbuffer")
local Device = require("device")
local Font = require("ui/font")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local InputContainer = require("ui/widget/container/inputcontainer")
local TextWidget = require("ui/widget/textwidget")
local Utf8Proc = require("ffi/utf8proc")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local Widget = require("ui/widget/widget")
local _ = require("gettext")
local T = require("ffi/util").template
local MapBar = require("whereabouts/mapbar")
local geo = require("whereabouts/geo")
local mapsymbols = require("whereabouts/mapsymbols")
local symbols = require("whereabouts/symbols")
local tilesource = require("whereabouts/tilesource")
local util = require("util")
local Screen = Device.screen

local WORLD_ZOOM = 2
local CLOSE_ZOOM = 5 -- from here on a country about fills the screen
local ALWAYS_LABELLED = 3
local COUNTRY_SIZE = { wide = 10, normal = 10, small = 7 } -- letters of the country names
-- Times this for each zoom past the closest map, which is enlarged, its city names with it; no more than the last.
local COUNTRY_GROWS, COUNTRY_MOST = 1.5, 2.2
local FADE = 0.55 -- how far the world map fades behind the book's places (0: not, 1: to white)
local CAPITAL = 0.72 -- height of a capital, of the size of the letters
local SCALE_W, SCALE_SIZE = 110, 12 -- the longest line of the scale, and its letters
local NOTE_TIME = 3 -- seconds a note stays
local KM_PER_MILE = 1.609344
local DIR = debug.getinfo(1, "S").source:match("^@(.*/)") or ""

-- Paints the pre-composed map buffer.
local MapCanvas = Widget:extend{
    map = nil, -- the owning MapWidget (its map_bb may be replaced)
}

function MapCanvas:paintTo(bb, x, y)
    self.dimen.x, self.dimen.y = x, y
    if self.map.map_bb then
        bb:blitFrom(self.map.map_bb, x, y, 0, 0, self.dimen.w, self.dimen.h)
    end
    self.map:_paintNote(bb, x, y)
end

-- The strip with the key to the markers.
local MapKey = Widget:extend{ map = nil }

function MapKey:paintTo(bb, x, y)
    self.map:_paintKey(bb, x, y)
end

local MapWidget = InputContainer:extend{
    source = nil,
    pins = nil,
    center = nil,
    zoom = nil,
    title = nil,
    views = nil,
    focus = nil,
    home = nil,
    fit_zoom = nil,
    moved = false, -- the reader has dragged the map
    on_pin_tap = nil,
    on_hold = nil,
    on_list = nil, -- the list button: only with views, unless
    list_always = false,
    on_shuffle = nil, -- the shuffle button: goes to another place, with a card (see goTo)
    hide_pins = false, -- the reader has hidden the places to see the map's own names
    on_pins_toggle = nil, -- (hidden) after the reader hides or shows them
    fade_switch = true, -- false: the reader wants no Fade Map switch
    fade_map = false, -- the world map is grey, so that the places stand out
    on_fade_toggle = nil, -- (faded) after the reader changes it
    bold_labels = false,
    on_close = nil,
    covers_fullscreen = true,
    dithered = true, -- greyscale tiles: ask UIManager for dithered refreshes
}

-- The strip between the map and the bar: its height, its height when the symbols need
-- two lines (only then, so the map gets the room) and the size of its letters.
local KEY_H, KEY_H_TWO, KEY_SIZE = 33, 42, 15

function MapWidget:_measure()
    -- still = { w, h }: only a picture of the map, never shown (the sleep screen).
    self.screen_w = self.still and self.still.w or Screen:getWidth()
    self.screen_h = self.still and self.still.h or Screen:getHeight()
    self.map_w = self.screen_w
    self.dimen = Geom:new{ x = 0, y = 0, w = self.screen_w, h = self.screen_h }
end

function MapWidget:init()
    self:_measure()
    self.row_h = Screen:scaleBySize(60)

    self.pin_r = Screen:scaleBySize(6)
    self.ring_w = Screen:scaleBySize(2)
    self.hit_r = Screen:scaleBySize(24)
    self.label_pad = Screen:scaleBySize(4)

    self:_setPins(self.pins)

    if Device:hasKeys() then
        self.key_events = { Close = { { Device.input.group.Back } } }
    end
    self:_layout()

    local center = self.center
    if center then
        self:_setView(center.lon or center[1], center.lat or center[2],
            self.zoom or self.source.min_zoom)
    elseif not self:_fitView() then
        self:_setView(0, 0, WORLD_ZOOM)
    end
    -- A page with several places opens on the first; Show on Map on the one chosen.
    if self.steps then
        if center then
            self.step = self:_stepOf(self.first) or 1
            self.stand_out = self:_stepOf(self.first) and self.first or nil
        else
            self:_goStep(1)
        end
    end
    self:_render()
end

-- Highest count first: drawn and labelled first. Before all, the place gone to.
function MapWidget:_setPins(pins)
    self.pins = pins or {}
    self.sorted_pins = {}
    for i, p in ipairs(self.pins) do self.sorted_pins[i] = p end
    table.sort(self.sorted_pins, function(a, b)
        local a_first, b_first = a.place.key == self.first, b.place.key == self.first
        if self.first and a_first ~= b_first then return a_first end
        if (a.count or 0) ~= (b.count or 0) then return (a.count or 0) > (b.count or 0) end
        return (a.place.name or "") < (b.place.name or "")
    end)
end

-- Sizes the map area, then (re)builds the bar,
-- the canvas, the map buffer and the gesture ranges to match.
function MapWidget:_layout()
    self.bar_h = self.row_h
    self.key_h = Screen:scaleBySize(self.key_two and KEY_H_TWO or KEY_H)
    local map_h = self.still and self.screen_h or self.screen_h - self.bar_h - self.key_h
    if self.map_bb and self.map_h ~= map_h then
        self.map_bb:free()
        self.map_bb = nil
    end
    self.map_h = map_h
    -- Room for two full screens of tiles plus slack,
    -- so redrawing or panning a little does not thrash the LRU.
    self.source:ensure_capacity(math.max(64,
        2 * tilesource.max_visible(self.map_w, self.map_h) + 16))
    if self.still then return end

    local map_range = Geom:new{ x = 0, y = 0, w = self.map_w, h = self.map_h }
    local screen_range = Geom:new{ x = 0, y = 0, w = self.screen_w, h = self.screen_h }
    self.ges_events = {
        Tap = { GestureRange:new{ ges = "tap", range = map_range } },
        TapKey = { GestureRange:new{ ges = "tap", range = Geom:new{ x = 0, y = self.map_h, w = self.map_w, h = self.key_h } } },
        Hold = { GestureRange:new{ ges = "hold", range = map_range } },
        Swipe = { GestureRange:new{ ges = "swipe", range = map_range } },
        -- A drag that takes 0.9 seconds or longer. It may end anywhere on the screen.
        Pan = { GestureRange:new{ ges = "pan", range = screen_range } },
        PanRelease = { GestureRange:new{ ges = "pan_release", range = screen_range } },
        Pinch = { GestureRange:new{ ges = "pinch", range = map_range } },
        Spread = { GestureRange:new{ ges = "spread", range = map_range } },
    }

    self.canvas = MapCanvas:new{
        map = self,
        dimen = Geom:new{ x = 0, y = 0, w = self.map_w, h = self.map_h },
    }
    self[1] = VerticalGroup:new{
        align = "left",
        self.canvas,
        MapKey:new{ map = self, dimen = Geom:new{ x = 0, y = 0, w = self.map_w, h = self.key_h } },
        self:_bar(),
    }
end

function MapWidget:_bar()
    -- Left: Maps, Fit All, List. Middle: Page/Chapter/Book. Right: zoom, then Close.
    local left = { { icon = "target", callback = function() self:fitAll() end } }
    if self.on_maps then table.insert(left, 1, { icon = "maps", callback = self.on_maps }) end
    if (self.views or self.list_always) and self.on_list then left[#left + 1] = { icon = "list", callback = self.on_list } end
    if self.on_shuffle then left[#left + 1] = { icon = "shuffle", callback = self.on_shuffle } end
    local right = {
        { icon = "minus", callback = function() self:zoomBy(-1) end },
        { icon = "plus", callback = function() self:zoomIn() end },
        { icon = "cross", callback = function() self:onClose() end },
    }
    return MapBar:new{
        width = self.screen_w,
        height = self.bar_h,
        y = self.map_h + self.key_h,
        views = self.views,
        title = self.title,
        -- The switches are small and just above: a finger a little low still means them.
        above = function(pos) return self:_tapSwitch(pos) end,
        left = left,
        right = right,
    }
end

-- View state: zoom z and the world-pixel centre (cx, cy) at that zoom.
function MapWidget:_setView(lon, lat, z)
    self.z = math.max(self.source.min_zoom, math.min(self.source.max_zoom, z))
    self.cx, self.cy = geo.project(lon, lat, self.z)
    self:_constrain()
end

-- Wraps x around the world and keeps the view inside the world vertically.
function MapWidget:_constrain()
    local world = geo.TILE * 2 ^ self.z
    if self.wrap == false then
        -- The picture stays on screen: centred when it is narrower than the screen.
        if self.map_w >= world then
            self.cx = world / 2
        else
            local half = self.map_w / 2
            self.cx = math.max(half, math.min(world - half, self.cx))
        end
    else
        self.cx = geo.wrap_x(self.cx, self.z)
    end
    if self.map_h >= world then
        self.cy = world / 2
    else
        local half = self.map_h / 2
        self.cy = math.max(half, math.min(world - half, self.cy))
    end
end

-- Gives the symbols of this view one line, or the higher strip when they need two. The
-- answer is always for the larger map, over the low strip: were it for the map as it is,
-- a symbol at the bottom edge could make the strip go up and down with every redraw.
-- The map gets taller or shorter at the bottom; what is on it stays where it is.
function MapWidget:_sizeKey()
    if self.still then return self:_constrain() end
    local map_h, cx, cy = self.map_h, self.cx, self.cy
    self.map_h = self.screen_h - self.bar_h - Screen:scaleBySize(KEY_H)
    self.cy = cy + (self.map_h - map_h) / 2
    self:_constrain()
    self.key_items = self:_keyItems()
    local two = not self:_fitsOneLine(self.key_items)
    local low_h, low_cy = self.map_h, self.cy
    self.map_h = map_h
    if two and self.key_two then
        self.cx, self.cy = cx, cy
    elseif two or self.key_two then
        self.key_two = two
        self:_layout()
        self.cy = low_cy + (self.map_h - low_h) / 2
        self:_constrain()
    end
end

-- Calls set, which fits the view to the size of the map, and once more if the symbols
-- of that view take room from the map. It starts from the low strip every time, so the
-- same places always give the same view.
function MapWidget:_fitWith(set)
    if self.key_two then
        self.key_two = false
        self:_layout()
    end
    set()
    self:_sizeKey()
    if self.key_two then
        set()
        self:_sizeKey()
    end
end

-- Where the map opens: all of a book's map, otherwise the focus or the pins.
function MapWidget:_fitView()
    if self.source.whole_view then
        self.moved = false
        local s = self.source
        local whole = require("whereabouts/picgeo").whole_zoom(s.w, s.h, self.map_w, self.map_h, s.min_zoom, s.max_zoom)
        -- close_up: how much closer than the whole of it the focus may be shown.
        if self.close_up and self.focus and self.focus[1] and self:_fitPins(self.focus, whole + self.close_up) then
            if self.z <= whole then
                self:_setView(0, 0, whole)
            else
                -- No blank paper beside the picture where the picture can fill the screen.
                local world = geo.TILE * 2 ^ self.z
                local function inside(c, side, room)
                    local reach = (world * side / math.max(s.w, s.h) - room) / 2
                    if reach <= 0 then return world / 2 end
                    return math.max(world / 2 - reach, math.min(world / 2 + reach, c))
                end
                self.cx, self.cy = inside(self.cx, s.w, self.map_w), inside(self.cy, s.h, self.map_h)
            end
            return true
        end
        self:_fitWith(function() self:_setView(0, 0, whole) end)
        return true
    end
    return self:_fitPins(self.focus or self.pins, self.fit_zoom)
end

-- Fits the view to pins, no closer than max_zoom. False when there are none.
function MapWidget:_fitPins(pins, max_zoom)
    self.moved = false
    local points, seen = {}, {}
    local function add(lon, lat)
        local id = lon .. "," .. lat -- repeats would make a one-place fit zoom right in
        if not seen[id] then
            seen[id] = true
            points[#points + 1] = { lon = lon, lat = lat }
        end
    end
    for _, pin in ipairs(pins) do add(pin.place.lon, pin.place.lat) end
    if #points == 0 then return false end
    self:_fitWith(function()
        local lon, lat, z = geo.fit(points, self.map_w, self.map_h,
            self.source.min_zoom, math.min(max_zoom or self.source.max_zoom, self.source.max_zoom), Screen:scaleBySize(48))
        self:_setView(lon, lat, z)
    end)
    return true
end

-- Rendering ------------------------------------------------------------------

local function approximate(pin)
    -- On a book's own map its fictional places are where the map draws them.
    if pin.place.on_book_map then return pin.place.approximate end
    return pin.place.fictional or pin.place.approximate
end

local function overlaps(a, b)
    return a.x < b.x + b.w and b.x < a.x + a.w and a.y < b.y + b.h and b.y < a.y + a.h
end

-- Text with a thin white outline, as on a printed map: it reads well on any
-- background and covers little of it.
local function paintOutlined(bb, tw, x, y, color)
    local d = Screen:scaleBySize(2)
    tw.fgcolor = Blitbuffer.COLOR_WHITE
    for dx = -d, d do
        for dy = -d, d do
            if dx * dx + dy * dy <= d * d + 1 and math.abs(dx) + math.abs(dy) >= d then
                tw:paintTo(bb, x + dx, y + dy)
            end
        end
    end
    tw.fgcolor = color or Blitbuffer.COLOR_BLACK
    tw:paintTo(bb, x, y)
end

-- V I E T N A M: capitals with room between them, as atlases name areas. Scripts
-- that join their letters, or have no capitals, stay as they are.
local function spaced(text)
    text = Utf8Proc.uppercase_dumb(text)
    local chars = util.splitToChars(text)
    for _, c in ipairs(chars) do
        local b = c:byte()
        if b == 0xCC or b == 0xCD or b >= 0xD4 and not c:find("^\225[\184-\187]") and not c:find("^\226\128") then return text end
    end
    return table.concat(chars, " ")
end

local LETTERING = {
    country = { size = 14, bold = true, spaced = true },
    region = { size = 12, spaced = true },
    water = { size = 14, italic = true },
    river = { size = 13, italic = true },
}
local PLAIN = { size = 14 } -- capitals, cities and towns alike: the markers tell them apart

-- strong: the one place that stands out (stand_out): larger and bold.
function MapWidget:_labelWidget(text, symbol, strong)
    local style = LETTERING[symbol] or PLAIN
    if strong then
        style = { size = style.size + 5, bold = true, spaced = style.spaced, italic = style.italic }
    end
    local face = style.italic and Font:getFace("noto/NotoSans-Italic.ttf", style.size) or Font:getFace("cfont", style.size)
    local max_width = math.floor(self.map_w / (style.spaced and 2 or 3))
    local bold = style.bold or self.bold_labels
    local tw = TextWidget:new{ text = style.spaced and spaced(text) or text, face = face, bold = bold, max_width = max_width }
    if style.spaced and tw:isTruncated() then
        tw:free()
        tw = TextWidget:new{ text = text, face = face, bold = bold, max_width = max_width }
    end
    return tw
end

-- Finds room for the name of hit, clear of boxes: beside its marker, or else
-- above or below it; that of an area on its middle, or else close by. The box
-- found is added to boxes. nil: no room.
function MapWidget:_placeLabel(hit, boxes)
    local sx, sy, symbol = hit.x, hit.y, hit.pin.symbol
    local tw = self:_labelWidget(hit.pin.label or hit.pin.place.name, symbol,
        self.stand_out ~= nil and hit.pin.place.key == self.stand_out)
    local size, pad = tw:getSize(), self.label_pad
    local w, h = size.w + 2 * pad, size.h
    local left, top = sx - math.floor(w / 2), sy - math.floor(h / 2)
    local spots
    if symbols.AREA[symbol] then
        -- With no marker the name says where it is: it stays over its spot or
        -- touches it. Zoomed in, a little further is still the same area.
        local gap, aside = math.floor(h / 3), math.floor(w / 3)
        spots = { { left, top }, { left, sy - h }, { left, sy }, { left - aside, top }, { left + aside, top } }
        if self.z >= CLOSE_ZOOM then
            for _, step in ipairs({ -2, 2, -3, 3 }) do spots[#spots + 1] = { left, top + step * h } end
        end
        spots[#spots + 1] = { sx + gap, top }
        spots[#spots + 1] = { sx - gap - w, top }
    else
        local outer = mapsymbols.radius(symbol, self.pin_r, approximate(hit.pin)) + self.ring_w
        spots = { { sx + outer + pad, top }, { sx - outer - pad - w, top }, { left, sy - outer - h }, { left, sy + outer } }
    end
    for _, at in ipairs(spots) do
        local try = { x = at[1], y = at[2], w = w, h = h }
        local free = try.x >= 0 and try.x + w <= self.map_w and try.y >= 0 and try.y + h <= self.map_h
        for _, other in ipairs(boxes) do
            if not free then break end
            free = not overlaps(try, other)
        end
        if free then
            try.tw = tw
            boxes[#boxes + 1] = try
            return try
        end
    end
    tw:free()
    return nil
end

local KEY = { capital = _("Capital"), city = _("City"), town = _("Town"), nature = _("Nature"),
    historic = _("Historic"), river = _("River"), other = _("Other") }

-- Country names, as atlases have them: bold capitals, so that they are not taken for
-- the cities, which the map prints in small letters. Smaller than the book's places.
function MapWidget:_countryGrows()
    local past = self.z - (self.source.pack_max_zoom or self.z)
    return past > 0 and math.min(COUNTRY_MOST, COUNTRY_GROWS ^ past) or 1
end
function MapWidget:_countryWidget(name, style)
    return TextWidget:new{ text = style == "wide" and spaced(name) or Utf8Proc.uppercase_dumb(name),
        face = Font:getFace("cfont", math.floor(COUNTRY_SIZE[style] * self:_countryGrows())), bold = true }
end

-- The picture of the map under its printed names; nil if it cannot be read.
local function read_map_under()
    local ok, bb = pcall(function() return require("ui/renderimage"):renderImageFile(DIR .. "countrydata.png") end)
    if not ok or not bb or bb:getType() == Blitbuffer.TYPE_BB8 then return ok and bb or nil end
    local grey = Blitbuffer.new(bb:getWidth(), bb:getHeight(), Blitbuffer.TYPE_BB8)
    grey:blitFrom(bb)
    bb:free()
    return grey
end

-- Finds the country names for this view and takes the printed ones off the map.
function MapWidget:_countryNames(left, top, boxes)
    if self.wrap == false then return {} end -- a book's own map
    local bb, pad = self.map_bb, Screen:scaleBySize(2)
    if self.map_under == nil then self.map_under = read_map_under() or false end
    if not self.map_under then return {} end -- the map's own names will have to do
    self.country_names = self.country_names or require("whereabouts/countrynames").new(require("whereabouts/countrydata"))
    self.country_sizes = self.country_sizes or {}
    local skip = {}
    for _i, hit in ipairs(self.hits) do
        if hit.label and hit.pin.symbol == "country" and hit.pin.place.country then skip[hit.pin.place.country] = true end
    end
    local base, grown = self.source:base_zoom(self.z)
    local view = { left = left, top = top, w = self.map_w, h = self.map_h, z = self.z, base = base, grown = grown }
    local names, off = self.country_names:place(view, {
        boxes = boxes,
        skip = skip,
        names = self.book_countries,
        measure = function(name, style)
            local key = self:_countryGrows() .. style .. name
            local size = self.country_sizes[key]
            if not size then
                local tw = self:_countryWidget(name, style)
                -- Only capitals: no room is needed for the rest of the line.
                local cap = math.ceil(tw.face.size * CAPITAL)
                size = { tw:getSize().w + 2 * pad, cap + 2 * pad, math.floor(tw:getBaseline() - cap - pad) }
                tw:free()
                self.country_sizes[key] = size
            end
            return size[1], size[2]
        end,
        printed_at = function(box)
            for y = box.y, box.y + box.h - 1, 2 do
                for x = box.x, box.x + box.w - 1 do
                    if bb:getPixel(x, y):getColor8().a < 20 then return true end
                end
            end
            return false
        end,
    })
    for _i, o in ipairs(off) do
        if grown == 1 then
            bb:blitFrom(self.map_under, o.x, o.y, o.sx, o.sy, o.sw, o.sh)
        else
            local part = Blitbuffer.new(o.sw, o.sh, Blitbuffer.TYPE_BB8)
            part:blitFrom(self.map_under, 0, 0, o.sx, o.sy, o.sw, o.sh)
            local x, y = math.floor(o.x), math.floor(o.y)
            local w, h = math.ceil(o.x + o.w) - x, math.ceil(o.y + o.h) - y
            part = require("ui/renderimage"):scaleBlitBuffer(part, w, h) -- frees part when it scales
            bb:blitFrom(part, x, y, 0, 0, w, h)
            part:free()
        end
    end
    for _i, n in ipairs(names) do
        n.x, n.y = n.x + pad, n.y - self.country_sizes[self:_countryGrows() .. n.style .. n.name][3]
    end
    return names
end

-- Calls fn(sx, sy) for every copy of (lon, lat) across the wrapped world within
-- margin of the screen.
function MapWidget:_eachCopy(lon, lat, margin, fn)
    local px, py = geo.project(lon, lat, self.z)
    local sy = math.floor(py - math.floor(self.cy - self.map_h / 2) + 0.5)
    local sx = math.floor(px - math.floor(self.cx - self.map_w / 2) + 0.5)
    if sy + margin < 0 or sy - margin >= self.map_h then return end
    if self.wrap == false then -- one picture, one copy
        if sx + margin >= 0 and sx - margin < self.map_w then fn(sx, sy) end
        return
    end
    local world = geo.TILE * 2 ^ self.z
    sx = sx - math.floor((sx + margin) / world) * world -- leftmost copy not left of the screen
    while sx - margin < self.map_w do
        fn(math.floor(sx + 0.5), sy)
        sx = sx + world
    end
end

-- The markers on the screen, in the order of the key: { text, symbol }. Without a
-- symbol: the ring of the approximate ones.
function MapWidget:_keyItems()
    local here, ring = {}, false
    for _i, pin in ipairs(self.hide_pins and {} or self.sorted_pins) do
        if not symbols.AREA[pin.symbol] then
            self:_eachCopy(pin.place.lon, pin.place.lat, self.pin_r + self.ring_w, function()
                here[pin.symbol] = true
                ring = ring or approximate(pin)
            end)
        end
    end
    local items = {}
    for _i, symbol in ipairs(symbols.ORDER) do
        if here[symbol] then items[#items + 1] = { KEY[symbol], symbol } end
    end
    if ring then items[#items + 1] = { _("Approximate") } end
    return items
end

-- The key: a strip between the map and the bar.
function MapWidget:_paintKey(bb, x, y)
    bb:paintRect(x, y, self.map_w, self.key_h, Blitbuffer.COLOR_WHITE)
    bb:paintRect(x, y, self.map_w, Screen:scaleBySize(1), Blitbuffer.COLOR_BLACK)
    local items = self.key_items or {}
    local switches, used = self:_switches()
    local width_left, left = self.map_w - used, x + used
    for _i, s in ipairs(switches) do self:_paintSwitch(bb, x, y, s) end
    if self.hide_pins then
        local tw = TextWidget:new{ text = _("Places Hidden"), face = Font:getFace("cfont", KEY_SIZE) }
        local size = tw:getSize()
        -- In the middle of the whole line, but never over the switches.
        local at = math.max(left, x + math.floor((self.map_w - size.w) / 2))
        tw:paintTo(bb, at, y + math.floor(self.key_h / 2) - math.floor(size.h / 2))
        tw:free()
        return
    end
    if #items == 0 then return end
    -- On one line if they fit. If not, on two, smaller only when those are too long as well.
    if not self.key_two and self:_paintKeyItems(bb, left, y, width_left, items, 1, KEY_SIZE) then return end
    for size = KEY_SIZE - 1, 8, -1 do
        if self:_paintKeyItems(bb, left, y, width_left, items, 2, size, size == 8) then return end
    end
end

-- Whether the items have room on one line beside the switches.
function MapWidget:_fitsOneLine(items)
    if #items == 0 then return true end
    local switches, used = self:_switches()
    for _i, s in ipairs(switches) do s.tw:free() end
    return self:_paintKeyItems(nil, used, 0, self.map_w - used, items, 1, KEY_SIZE)
end

-- Paints the key's items on one line or two, always from the same spot beside the
-- switches, so that they do not jump about from view to view. Two lines stand in
-- columns. False, with nothing painted, when they do not fit at this size, unless
-- must is set. Without bb it only says whether they fit.
function MapWidget:_paintKeyItems(bb, x, y, w, items, lines, size, must)
    local pad, r = self.label_pad, self.pin_r * size / 13
    local outer = mapsymbols.radius("city", r)
    -- An odd one goes to the second line: Approximate, the widest, is then in the last column.
    local first = lines == 1 and #items or math.floor(#items / 2)
    local columns = #items - (lines == 1 and 0 or first)
    local widths, total = {}, 0
    for i, item in ipairs(items) do
        item.tw = TextWidget:new{ text = item[1], face = Font:getFace("cfont", size) }
        item.line = i <= first and 1 or 2
        item.column = i <= first and i or i - first
        widths[item.column] = math.max(widths[item.column] or 0, 2 * outer + pad + item.tw:getSize().w)
    end
    for _i, width in ipairs(widths) do total = total + width end
    local gap = math.min(4 * pad, math.floor((w - total) / (columns + 1)))
    local fits = gap >= pad or must
    if fits and bb then
        local at = { x + gap }
        for c = 2, columns do at[c] = at[c - 1] + widths[c - 1] + gap end
        for _i, item in ipairs(items) do
            local left = at[item.column]
            -- Two lines stand a little apart from the edges of the strip.
            local mid = y + math.floor(self.key_h * (lines == 1 and 0.5 or item.line == 1 and 0.28 or 0.74))
            if item[2] then mapsymbols.draw(bb, item[2], left + outer, mid, r, 0)
            else mapsymbols.ring(bb, left + outer, mid, r) end
            item.tw:paintTo(bb, left + 2 * outer + pad, mid - math.floor(item.tw:getSize().h / 2))
        end
    end
    for _i, item in ipairs(items) do item.tw:free() end
    return fits
end

-- The scale: kilometres over the line, miles under it, for the middle of the map (a
-- flat map stretches towards the poles). nil for a book's own map, where no scale is
-- known, and when the reader has turned it off.
function MapWidget:_scale()
    if self.wrap == false or self.scale == false or self.card then return nil end -- the card needs its room
    local _lon, lat = geo.unproject(self.cx, self.cy, self.z)
    local px = 1 / geo.km_per_px(lat, self.z)
    local longest = Screen:scaleBySize(SCALE_W)
    local km = geo.round_length(longest / px)
    local mi = geo.round_length(longest / px / KM_PER_MILE)
    return { km = km, km_w = math.floor(km * px + 0.5), mi = mi, mi_w = math.floor(mi * KM_PER_MILE * px + 0.5) }
end

-- What lies over the map: the scale at the bottom left, as in an atlas. Each has x, y,
-- w, h and paint(bb).
function MapWidget:_overlays()
    local list, margin = {}, Screen:scaleBySize(8)
    local s = self:_scale()
    if s then
        local face = Font:getFace("cfont", SCALE_SIZE)
        local thick, tick, gap = Screen:scaleBySize(2), Screen:scaleBySize(4), Screen:scaleBySize(2)
        local km = TextWidget:new{ text = T(_("%1 km"), s.km), face = face }
        local mi = TextWidget:new{ text = T(_("%1 mi"), s.mi), face = face }
        local km_w, mi_w = km:getSize().w, mi:getSize().w
        local letters, long = km:getSize().h, math.max(s.km_w, s.mi_w)
        -- Each number stands at its own mark.
        local km_x = math.max(0, s.km_w - math.floor((thick + km_w) / 2))
        local mi_x = math.max(0, s.mi_w - math.floor((thick + mi_w) / 2))
        local b = { x = margin, h = 2 * (letters + gap) + thick, w = math.max(long, km_x + km_w, mi_x + mi_w) }
        b.y = self.map_h - margin - b.h
        -- The card that goes through the page's places has the bottom to itself.
        if self.steps then b.y = b.y - Screen:scaleBySize(52) - margin end
        b.paint = function(bb)
            local mid = b.y + letters + gap
            local function lines(colour, d)
                local function rect(x, y, w, h) bb:paintRect(x - d, y - d, w + 2 * d, h + 2 * d, colour) end
                rect(b.x, mid, long, thick)
                rect(b.x, mid - tick, thick, 2 * tick + thick)
                rect(b.x + s.km_w - thick, mid - tick, thick, tick)
                rect(b.x + s.mi_w - thick, mid + thick, thick, tick)
            end
            lines(Blitbuffer.COLOR_WHITE, Screen:scaleBySize(2))
            paintOutlined(bb, km, b.x + km_x, b.y)
            paintOutlined(bb, mi, b.x + mi_x, mid + thick + gap)
            lines(Blitbuffer.COLOR_BLACK, 0)
        end
        b.free = function() km:free() mi:free() end
        list[#list + 1] = b
    end
    return list
end

-- A note over the map that goes by itself: { above = string or nil, text, name = string or nil }.
-- nil takes away the one there is.
function MapWidget:say(note)
    if self.note_off then UIManager:unschedule(self.note_off) end
    local old = self.note and self.note_box
    self.note, self.note_box, self.note_off = note, nil, nil
    if note then
        self.note_off = function() self:say(nil) end
        UIManager:scheduleIn(NOTE_TIME, self.note_off)
    end
    -- The box is known once it is painted.
    UIManager:setDirty(self, function() return "ui", self.note_box or old or self.dimen end)
end

-- The note: a white card at the bottom of the map, near the buttons, where one looks.
function MapWidget:_paintNote(bb, x, y)
    local note = self.note
    if not note then return end
    local margin, side, edge = Screen:scaleBySize(10), Screen:scaleBySize(18), Screen:scaleBySize(8)
    local line = Screen:scaleBySize(1)
    local above = note.above and TextWidget:new{ text = note.above, face = Font:getFace("cfont", 14) }
    local text = TextWidget:new{ text = note.name and note.text .. " " or note.text, face = Font:getFace("cfont", 17) }
    local room = self.map_w - 2 * (margin + side) - text:getSize().w
    local name = TextWidget:new{ text = note.name or "", face = Font:getFace("cfont", 17), bold = true, max_width = math.max(room, 1) }
    local above_w, above_h = 0, 0
    if above then above_w, above_h = above:getSize().w, above:getSize().h end
    local text_w = text:getSize().w + name:getSize().w
    local text_h = math.max(text:getSize().h, name:getSize().h)
    local w, h = math.max(above_w, text_w) + 2 * side, above_h + text_h + 2 * edge
    local left, top = math.floor((self.map_w - w) / 2), self.map_h - margin - h
    -- Over the scale there is no room beside it: above it then.
    if self.steps_box then top = self.steps_box.y - margin - h end
    local scale = self.scale_box
    if scale and left < scale.x + scale.w + margin then top = math.min(top, scale.y - margin - h) end
    left, top = x + left, y + top
    local r = Screen:scaleBySize(14)
    bb:paintRoundedRect(left, top, w, h, Blitbuffer.COLOR_BLACK, r)
    bb:paintRoundedRect(left + line, top + line, w - 2 * line, h - 2 * line, Blitbuffer.COLOR_WHITE, r - line)
    if above then
        above:paintTo(bb, left + math.floor((w - above_w) / 2), top + edge)
        above:free()
    end
    local at = left + math.floor((w - text_w) / 2)
    text:paintTo(bb, at, top + edge + above_h)
    name:paintTo(bb, at + text:getSize().w, top + edge + above_h)
    text:free()
    name:free()
    self.note_box = Geom:new{ x = left, y = top, w = w, h = h }
end

-- The map itself. The world map has a picture for each whole zoom, up to the closest it
-- has: between them, and closer than that, the nearest one is painted small and enlarged.
function MapWidget:_paintTiles(bb, left, top)
    local source, w, h = self.source, self.map_w, self.map_h
    local function tiles(to, x, y, tw, th, z)
        for _, t in ipairs(tilesource.visible_tiles(x + tw / 2, y + th / 2, tw, th, z, self.wrap == false)) do
            local tile = source:tile(z, t.x, t.y)
            if tile then to:blitFrom(tile, t.dx, t.dy) end
        end
    end
    local base, grown = source:base_zoom(self.z)
    if grown == 1 then return tiles(bb, left, top, w, h, base) end
    local x, y = math.floor(left / grown), math.floor(top / grown)
    local sw, sh = math.ceil((left + w) / grown) + 1 - x, math.ceil((top + h) / grown) + 1 - y
    local small = Blitbuffer.new(sw, sh, Blitbuffer.TYPE_BB8)
    small:fill(Blitbuffer.COLOR_WHITE)
    tiles(small, x, y, sw, sh, base)
    local big = require("ui/renderimage"):scaleBlitBuffer(small, math.floor(sw * grown + 0.5), math.floor(sh * grown + 0.5)) -- frees small
    bb:blitFrom(big, 0, 0, math.floor(left - x * grown + 0.5), math.floor(top - y * grown + 0.5), w, h)
    big:free()
end

function MapWidget:_render()
    self:_sizeKey()
    if not self.map_bb then
        self.map_bb = Blitbuffer.new(self.map_w, self.map_h, Blitbuffer.TYPE_BB8)
    end
    local bb = self.map_bb
    bb:fill(Blitbuffer.COLOR_WHITE)

    local left = math.floor(self.cx - self.map_w / 2)
    local top = math.floor(self.cy - self.map_h / 2)
    self:_paintTiles(bb, left, top)
    local outer = self.pin_r + self.ring_w

    -- Screen position of each pin, every copy across the wrapped world that is on screen.
    self.hits = {}
    local dots = {}
    local touching = 4 * self.pin_r * self.pin_r
    -- Joins pin to the marker it touches, if any.
    local function join(pin, sx, sy)
        for _i, hit in ipairs(self.hits) do
            local dx, dy = hit.x - sx, hit.y - sy
            if not hit.area and dx * dx + dy * dy < touching then
                hit.others = hit.others or {}
                hit.others[#hit.others + 1] = pin
                hit.all = hit.all or { hit.pin }
                hit.all[#hit.all + 1] = pin
                return true
            end
        end
        return false
    end
    for _, pin in ipairs(self.hide_pins and {} or self.sorted_pins) do
        local area = symbols.AREA[pin.symbol] or false
        self:_eachCopy(pin.place.lon, pin.place.lat, outer, function(sx, sy)
            -- A pin that touches one named more often belongs to it, until
            -- zooming in gives it room. The name of an area can go elsewhere.
            if not area and join(pin, sx, sy) then
                dots[#dots + 1] = { x = sx, y = sy, pin = pin }
            else
                self.hits[#self.hits + 1] = { pin = pin, x = sx, y = sy, area = area }
            end
        end)
    end

    -- Names stay clear of the scale, which is painted last.
    local boxes, overlays = {}, self:_overlays()
    for i, b in ipairs(overlays) do boxes[i] = b end
    self.scale_box = overlays[1]
    -- And of the card at the bottom.
    if self.steps then
        local h, margin = Screen:scaleBySize(52), Screen:scaleBySize(8)
        local w = math.min(self.map_w - 2 * margin, Screen:scaleBySize(320))
        boxes[#boxes + 1] = { x = math.floor((self.map_w - w) / 2), y = self.map_h - h - margin, w = w, h = h }
    end
    -- Pin labels also stay clear of every marker, but the places named most are labelled in any case.
    local labels = {}
    for i, box in ipairs(boxes) do labels[i] = box end
    for _, h in ipairs(self.hits) do
        if not h.area then
            local r = mapsymbols.radius(h.pin.symbol, self.pin_r, approximate(h.pin)) + self.ring_w
            boxes[#boxes + 1] = { x = h.x - r, y = h.y - r, w = 2 * r, h = 2 * r }
        end
    end
    -- Where the world is narrower than the screen, a place shown twice is named
    -- once, nearest the middle; its other copy is a dot.
    local named = {}
    for _, h in ipairs(self.hits) do
        local best = named[h.pin]
        if not best or math.abs(h.x - self.map_w / 2) < math.abs(best.x - self.map_w / 2) then named[h.pin] = h end
    end
    for i, h in ipairs(self.hits) do
        if named[h.pin] == h then
            h.label = self:_placeLabel(h, boxes)
            if not h.label and i <= ALWAYS_LABELLED and not h.area then
                h.label = self:_placeLabel(h, labels)
                boxes[#boxes + 1] = h.label
            elseif h.label then
                labels[#labels + 1] = h.label
            end
        end
        if not h.label then dots[#dots + 1] = h end
    end
    -- An area with no room for its name is a grey dot, or joins the marker there.
    for i = #self.hits, 1, -1 do
        local h = self.hits[i]
        if h.area and not h.label and join(h.pin, h.x, h.y) then table.remove(self.hits, i) end
    end
    local names = self:_countryNames(left, top, boxes)
    local faded = self.fade_map and self:_canFade()
    if faded then bb:lightenRect(0, 0, self.map_w, self.map_h, FADE) end
    -- The countries the reader is reading about keep their names in black.
    local about = faded and self:_countriesOfPins() or {}
    for _, n in ipairs(names) do
        local tw = self:_countryWidget(n.name, n.style)
        paintOutlined(bb, tw, n.x, n.y, faded and not about[n.code] and Blitbuffer.COLOR_GRAY_5 or nil)
        tw:free()
    end
    -- A full pin always has its name. The rest are small dots: zoom in to see.
    -- Guesses first, so that they never cover a known place.
    for _, guess in ipairs({ true, false }) do
        for _, d in ipairs(dots) do
            local r, edge = self.pin_r * 0.55, Screen:scaleBySize(1)
            if (approximate(d.pin) or false) == guess then
                if symbols.AREA[d.pin.symbol] then mapsymbols.spot(bb, d.x, d.y, r, edge)
                elseif guess then mapsymbols.ring(bb, d.x, d.y, r, edge)
                else mapsymbols.draw(bb, d.pin.symbol, d.x, d.y, r, edge) end
            end
        end
    end
    for _, guess in ipairs({ true, false }) do
        for _, h in ipairs(self.hits) do
            if h.label and not h.area and (approximate(h.pin) or false) == guess then
                mapsymbols.draw(bb, h.pin.symbol, h.x, h.y, self.pin_r, self.ring_w, guess)
            end
        end
    end
    for _, h in ipairs(self.hits) do
        local box = h.label
        if box then
            paintOutlined(bb, box.tw, box.x + self.label_pad, box.y)
            box.tw:free()
            h.label, h.box = nil, h.area and box or nil
        end
    end
    for _, b in ipairs(overlays) do
        b.paint(bb)
        if b.free then b.free() end
    end
    self.card_box = self.card and require("whereabouts/mapcard").paint(bb, self.card, self.map_w, self.map_h, Screen:scaleBySize(12))
    self.steps_box = self.steps and require("whereabouts/mapsteps").paint(bb, self.steps, self.step, self.map_w,
        self.map_h, Screen:scaleBySize(8)) or nil
end

-- Hides the places, or shows them again.
function MapWidget:togglePins()
    self.hide_pins = not self.hide_pins
    if self.on_pins_toggle then self.on_pins_toggle(self.hide_pins) end
    self:_refresh()
    return true
end

-- Fades the world map behind the places, or brings it back.
function MapWidget:toggleFade()
    self.fade_map = not self.fade_map
    if self.on_fade_toggle then self.on_fade_toggle(self.fade_map) end
    self:_refresh()
    return true
end

-- { [ISO code] = true } for every country with one of the places in it, on the screen or not.
function MapWidget:_countriesOfPins()
    local codes = {}
    for _i, pin in ipairs(self.sorted_pins) do
        if pin.place.country then codes[pin.place.country] = true end
    end
    return codes
end

-- There is something to fade, and something to fade it behind. A book's own map
-- keeps its looks: the names on it are the book's.
function MapWidget:_canFade()
    return self.fade_switch and self.wrap ~= false and not self.hide_pins and #self.sorted_pins > 0
end

-- The small on/off switches at the left end of the key line: Places, then Fade Map
-- when it would do something. The right end is just above Close.
function MapWidget:_switches()
    local list = { { text = _("Places"), on = not self.hide_pins, toggle = self.togglePins } }
    if self:_canFade() then
        list[2] = { text = _("Fade Map"), on = self.fade_map, toggle = self.toggleFade }
    end
    local pad, x = self.label_pad, 0
    for _i, s in ipairs(list) do
        s.tw = TextWidget:new{ text = s.text, face = Font:getFace("cfont", KEY_SIZE) }
        s.h = Screen:scaleBySize(20)
        s.w = 2 * s.h
        s.x, s.label_w = x, s.tw:getSize().w
        x = x + s.label_w + s.w + 3 * pad
    end
    return list, x
end

function MapWidget:_paintSwitch(bb, x, y, s)
    local pad, line = self.label_pad, Screen:scaleBySize(1)
    local mid = y + math.floor(self.key_h / 2)
    local tx = x + s.x + pad
    s.tw:paintTo(bb, tx, mid - math.floor(s.tw:getSize().h / 2))
    local sx = tx + s.label_w + pad
    local r = math.floor(s.h / 2)
    local sy = mid - r
    bb:paintRoundedRect(sx, sy, s.w, s.h, Blitbuffer.COLOR_BLACK, r)
    if not s.on then bb:paintRoundedRect(sx + line, sy + line, s.w - 2 * line, s.h - 2 * line, Blitbuffer.COLOR_WHITE, r - line) end
    bb:paintCircle(s.on and sx + s.w - r or sx + r, mid, r - 2 * line, s.on and Blitbuffer.COLOR_WHITE or Blitbuffer.COLOR_BLACK)
    s.tw:free()
end

function MapWidget:_refresh()
    self:_render()
    UIManager:setDirty(self, "ui")
end

-- Actions --------------------------------------------------------------------

-- dz: in steps of the buttons.
function MapWidget:zoomBy(dz)
    dz = dz * self.source.zoom_step
    -- Out to one whole world, not several side by side.
    local least = self.source.min_zoom
    while geo.TILE * 2 ^ (least + 1) <= math.max(self.map_w, self.map_h) do least = least + 1 end
    local z = self.z + dz
    -- The world map keeps to its steps: three of them are a whole zoom, exactly.
    if self.wrap ~= false then z = math.floor(z / self.source.zoom_step + 0.5) * self.source.zoom_step end
    z = math.max(math.min(self.z, least), math.min(self.source.max_zoom, z))
    if z == self.z then return true end
    local f = 2 ^ (z - self.z)
    self.cx, self.cy, self.z = self.cx * f, self.cy * f, z
    self:_constrain()
    self:_refresh()
    return true
end

-- Centres the map on a place, close enough to see what is around it. card: what to say
-- about it at the bottom (see mapcard), until the reader moves on.
local GO_ZOOM = { country = 4, region = 5, water = 5 }
function MapWidget:goTo(place, symbol, card)
    -- Gone to from the list: the card of the page's places follows.
    if self.steps and not card then self.step = self:_stepOf(place.key) or self.step end
    self.first = place.key
    self.card, self.stand_out = card, (card or self:_stepOf(place.key)) and place.key or nil
    if card then self.hide_pins = false end
    self:_setPins(self.pins)
    self:_setView(place.lon, place.lat, GO_ZOOM[symbol] or 6)
    self.moved = true
    self:_refresh()
end

-- To the next place the page names (by -1: the one before), round and round.
function MapWidget:stepBy(by)
    local n = #self.steps
    self.step = self.step and (self.step - 1 + by) % n + 1 or (by > 0 and 1 or n)
    self.hide_pins = false
    self:_goStep(self.step)
    self:_refresh()
    return true
end

-- Which of the page's places has this key, or nil.
function MapWidget:_stepOf(key)
    for i, pin in ipairs(self.steps or {}) do
        if pin.place.key == key then return i end
    end
end

-- Centres the map on the page's i-th place and makes it stand out.
function MapWidget:_goStep(i)
    local pin = self.steps[i]
    self.step, self.first, self.stand_out = i, pin.place.key, pin.place.key
    self:_setPins(self.pins)
    self:_setView(pin.place.lon, pin.place.lat, GO_ZOOM[pin.symbol] or 6)
    self.moved = true
end

function MapWidget:_onSteps(pos)
    local b = self.steps and self.steps_box
    return b and pos.x >= b.x and pos.x < b.x + b.w and pos.y >= b.y and pos.y < b.y + b.h and b or nil
end

function MapWidget:_dropCard()
    if self.card then self.card, self.stand_out = nil, nil end
end

-- The + button.
function MapWidget:zoomIn()
    if not self.home or self.moved then return self:zoomBy(1) end
    self:_setView(self.home.lon, self.home.lat, self.z + self.source.zoom_step)
    self:_refresh()
    return true
end

-- The target button: where the map opens, or when it is there already, every pin.
function MapWidget:fitAll()
    self:_dropCard()
    local x, y, z = self.cx, self.cy, self.z
    if self.source.whole_view then self:_fitView()
    elseif self.focus then self:_fitPins(self.focus, self.fit_zoom) end
    if self.cx == x and self.cy == y and self.z == z then self:_fitPins(self.pins) end
    self:_refresh()
    return true
end

-- Replaces whichever of the fields are given and re-renders;
-- refits to the focus or the pins when refit is true. The widget stays open.
function MapWidget:update(args)
    if args.pins ~= nil then self:_setPins(args.pins) end
    if args.title ~= nil and args.title ~= self.title then
        self.title = args.title
    end
    if args.views ~= nil then self.views = args.views or nil end
    if args.views ~= nil or args.title ~= nil then self:_layout() end
    for _i, field in ipairs({ "bold_labels", "fade_switch", "fade_map", "scale", "book_countries" }) do
        if args[field] ~= nil then self[field] = args[field] end
    end
    local first_step
    if args.steps ~= nil then
        -- The same page again (a place was changed): stays at the place gone to.
        local at, was = self.steps and self.steps[self.step].place.key, self.step
        if at and self.stand_out == at then self.stand_out = nil end
        self.steps, self.step = args.steps or nil, nil
        if self.steps then
            if at then
                self.step = self:_stepOf(at) or math.min(was, #self.steps)
                self.stand_out = self.steps[self.step].place.key
            else
                first_step = true -- Page view anew: on to its first place
            end
        end
    end
    for _i, field in ipairs({ "focus", "home", "fit_zoom" }) do
        if args[field] ~= nil then self[field] = args[field] or nil end
    end
    if args.refit then
        if not self:_fitView() then self:_setView(0, 0, WORLD_ZOOM) end
    else
        self:_constrain()
    end
    if first_step then self:_goStep(1) end
    self:_refresh()
    return true
end

-- The screen was turned while the map is open: lays it out again around the same
-- spot. The reader below turns the screen in the same event, maybe after this.
function MapWidget:onSetRotationMode()
    UIManager:nextTick(function()
        if self.closed or (Screen:getWidth() == self.screen_w and Screen:getHeight() == self.screen_h) then return end
        self:_measure()
        if self.map_bb then
            self.map_bb:free()
            self.map_bb = nil
        end
        self:_layout()
        self:_constrain()
        self:_refresh()
    end)
end
MapWidget.onScreenResize = MapWidget.onSetRotationMode

-- Drags the map with the finger: the view moves against its way from one spot to another.
function MapWidget:_drag(from, to)
    self.moved = true
    self:_dropCard()
    self.cx = self.cx - (to.x - from.x)
    self.cy = self.cy - (to.y - from.y)
    self:_constrain()
    self:_refresh()
    return true
end

function MapWidget:onSwipe(_, ges)
    self.pan_from = nil
    -- Across the card: on to the next place, as a page is turned.
    if self:_onSteps(ges.pos) and (ges.direction == "west" or ges.direction == "east") then
        return self:stepBy(ges.direction == "west" and 1 or -1)
    end
    return self:_drag(ges.pos, ges.end_pos or ges.pos)
end

-- While the finger moves only where it began is noted: redrawing the map all the time is
-- too much for e-ink. A quick drag ends as a swipe, a slow one as a pan_release.
function MapWidget:onPan(_, ges)
    local rel = ges.relative
    if not rel then return false end
    local from = { x = ges.pos.x - rel.x, y = ges.pos.y - rel.y }
    self.pan_from = from.y < self.map_h and not self:_onSteps(from) and from or nil
    return self.pan_from ~= nil
end

function MapWidget:onPanRelease(_, ges)
    local from = self.pan_from
    self.pan_from = nil
    -- A slow swipe across the card: onPan leaves it alone.
    local rel = ges.relative
    if not from and rel and self:_onSteps({ x = ges.pos.x - rel.x, y = ges.pos.y - rel.y })
        and math.abs(rel.x) > math.abs(rel.y) then
        return self:stepBy(rel.x < 0 and 1 or -1)
    end
    return from ~= nil and self:_drag(from, ges.pos)
end

-- Two fingers move the world map three steps, a whole zoom: the quick way.
function MapWidget:_pinchSteps() return self.wrap == false and 1 or 3 end

function MapWidget:onPinch()
    return self:zoomBy(-self:_pinchSteps())
end

function MapWidget:onSpread()
    return self:zoomBy(self:_pinchSteps())
end

function MapWidget:onHold(_, ges)
    if not self.on_hold then return true end
    local world = geo.TILE * 2 ^ self.z
    local px = geo.wrap_x(self.cx - self.map_w / 2 + ges.pos.x, self.z)
    local py = math.max(0, math.min(world, self.cy - self.map_h / 2 + ges.pos.y))
    local lon, lat = geo.unproject(px, py, self.z)
    self.on_hold(lon, lat)
    return true
end

-- Taps on the switches at the left end of the key line.
-- Turns the switch at pos; false if there is none.
function MapWidget:_tapSwitch(pos)
    local switches, used = self:_switches()
    local hit
    for _i, s in ipairs(switches) do
        s.tw:free()
        if pos.x >= s.x and pos.x < used then hit = s end
    end
    return hit ~= nil and (hit.toggle(self) or true)
end

function MapWidget:onTapKey(_, ges)
    self:_tapSwitch(ges.pos)
    return true
end

function MapWidget:onTap(_, ges)
    -- A tap on the card goes on to another place; one beside it takes it away.
    local card = self.card and self.card_box
    if card and self.on_shuffle and ges.pos.x >= card.x and ges.pos.x < card.x + card.w
        and ges.pos.y >= card.y and ges.pos.y < card.y + card.h then
        self.on_shuffle()
        return true
    end
    local bar = self:_onSteps(ges.pos)
    if bar then
        if ges.pos.x < bar.x + bar.arrow_w then return self:stepBy(-1) end
        if ges.pos.x >= bar.x + bar.w - bar.arrow_w or not self.step then return self:stepBy(1) end
        if self.on_pin_tap then self.on_pin_tap(self.steps[self.step]) end
        return true
    end
    local best, best_d2
    local limit2 = self.hit_r * self.hit_r
    for _, h in ipairs(self.hits or {}) do
        local dx, dy = ges.pos.x - h.x, ges.pos.y - h.y
        local d2 = dx * dx + dy * dy
        if h.box then
            -- An area is its name. A marker close to the finger goes first.
            local inside = ges.pos.x >= h.box.x and ges.pos.x < h.box.x + h.box.w
                and ges.pos.y >= h.box.y and ges.pos.y < h.box.y + h.box.h
            d2 = inside and limit2 / 4 or math.huge
        end
        if d2 <= limit2 and (not best_d2 or d2 < best_d2) then best, best_d2 = h, d2 end
    end
    if best and self.on_pin_tap then self.on_pin_tap(best.pin, best.others)
    elseif card then
        self:_dropCard()
        self:_refresh()
    end
    return true
end

function MapWidget:onShow()
    UIManager:setDirty(self, "full")
    return true
end

function MapWidget:onClose()
    UIManager:close(self, "full")
    return true
end

function MapWidget:onCloseWidget()
    self.closed = true
    if self.map_bb then
        self.map_bb:free()
        self.map_bb = nil
    end
    if self.map_under then self.map_under:free() end
    self.map_under = nil
    if self.note_off then UIManager:unschedule(self.note_off) end
    self.note, self.note_off = nil, nil
    self.source:clear()
    if self.on_close then self.on_close() end
end

return MapWidget
