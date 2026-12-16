-- Draws the markers of symbols.lua. Device-only, like mapwidget.lua.
local Blitbuffer = require("ffi/blitbuffer")

local BLACK, WHITE = Blitbuffer.COLOR_BLACK, Blitbuffer.COLOR_WHITE

local M = {}

-- Sizes, as parts of a pin's.
local SIZE = { capital = 1.5, city = 1.2, town = 0.85, nature = 1.1, historic = 1.15, river = 0.55, other = 0.85 }

local STAR = {}
for i = 0, 9 do
    local r = i % 2 == 0 and 1 or 0.45
    STAR[#STAR + 1] = { math.sin(i * math.pi / 5) * r, -math.cos(i * math.pi / 5) * r }
end
local SHAPES = {
    capital = STAR,
    nature = { { 0, -1 }, { 1, 0.8 }, { -1, 0.8 } },
    other = { { -1, -1 }, { 1, -1 }, { 1, 1 }, { -1, 1 } },
    historic = { { -1, 1 }, { -1, -1 }, { -0.6, -1 }, { -0.6, -0.5 }, { -0.2, -0.5 }, { -0.2, -1 }, { 0.2, -1 },
        { 0.2, -0.5 }, { 0.6, -0.5 }, { 0.6, -1 }, { 1, -1 }, { 1, 1 }, { 0.3, 1 }, { 0.3, 0.35 }, { -0.3, 0.35 }, { -0.3, 1 } },
}

-- A guess is drawn smaller: with its ring it is about as large as a known place.
local GUESS = 0.7

-- Half the size of a marker drawn for a pin of radius r.
local function size_of(symbol, r, approximate)
    return math.max(2, math.floor(r * (SIZE[symbol] or 1) * (approximate and GUESS or 1) + 0.5))
end

-- The dashed ring round a marker of that size: its outer radius and its thickness.
-- Shapes with corners need a little more room than round ones.
local ROOM = { nature = 1.15, other = 1.2, historic = 1.2 }
local function ring_of(symbol, size)
    local r = math.max(4, math.floor(size * (ROOM[symbol] or 1) + 0.5))
    local thick = math.max(2, math.floor(r * 0.17 + 0.5))
    return r + math.max(3, math.floor(r * 0.3 + 0.5)) + thick, thick
end

-- The same, with the ring of an approximate place.
function M.radius(symbol, r, approximate)
    local size = size_of(symbol, r, approximate)
    return approximate and (ring_of(symbol, size)) or size
end

-- The rows of a shape of radius r: { { y, from, to }, ... }.
local cache = {}
local function rows_of(symbol, r)
    local id = symbol .. r
    if cache[id] then return cache[id] end
    local shape, rows = SHAPES[symbol], {}
    for y = -r, r - 1 do
        local at, xs = (y + 0.5) / r, {}
        for i, a in ipairs(shape) do
            local b = shape[i % #shape + 1]
            if (a[2] <= at) ~= (b[2] <= at) then
                xs[#xs + 1] = r * (a[1] + (at - a[2]) / (b[2] - a[2]) * (b[1] - a[1]))
            end
        end
        table.sort(xs)
        for i = 1, #xs - 1, 2 do
            local from, to = math.floor(xs[i] + 0.5), math.floor(xs[i + 1] + 0.5)
            if to > from then rows[#rows + 1] = { y, from, to } end
        end
    end
    cache[id] = rows
    return rows
end

local function fill(bb, symbol, x, y, r, colour, grow)
    for _, row in ipairs(rows_of(symbol, r)) do
        bb:paintRect(x + row[2] - grow, y + row[1] - grow, row[3] - row[2] + 2 * grow, 1 + 2 * grow, colour)
    end
end

-- The rows of a dashed ring: { { y, from, to }, ... }.
local rings = {}
local function ring_rows(out, thick)
    local id = out .. "/" .. thick
    if rings[id] then return rings[id] end
    local rows, dashes = {}, math.max(6, math.min(10, math.floor(math.pi * out / (2 * thick) + 0.5)))
    for y = -out, out do
        local from
        for x = -out, out + 1 do
            local d = math.sqrt(x * x + y * y) - 0.3
            local on = d <= out and d > out - thick and (math.atan2(y, x) / (2 * math.pi) * dashes + 0.3) % 1 < 0.6
            if on and not from then
                from = x
            elseif from and not on then
                rows[#rows + 1] = { y, from, x }
                from = nil
            end
        end
    end
    rings[id] = rows
    return rows
end

local function ring(bb, x, y, out, thick)
    for _, row in ipairs(ring_rows(out, thick)) do
        bb:paintRect(x + row[2], y + row[1], row[3] - row[2], 1, BLACK)
    end
end

-- A marker centred on (x, y) for a pin of radius r, with a white edge. A dashed
-- ring round it says its spot is approximate.
function M.draw(bb, symbol, x, y, r, edge, approximate)
    local size = size_of(symbol, r, approximate)
    if approximate then
        local out, thick = ring_of(symbol, size)
        bb:paintCircle(x, y, out + math.floor(edge / 2), WHITE)
        ring(bb, x, y, out, thick)
        edge = 0
    end
    if SHAPES[symbol] then
        fill(bb, symbol, x, y, size, WHITE, edge)
        fill(bb, symbol, x, y, size, BLACK, 0)
        return
    end
    bb:paintCircle(x, y, size + edge, WHITE)
    bb:paintCircle(x, y, size, BLACK)
    if symbol == "city" then
        bb:paintCircle(x, y, math.floor(size * 0.7), WHITE)
        bb:paintCircle(x, y, math.max(1, math.floor(size * 0.42)), BLACK)
    end
end

-- The ring alone, as large as a city's marker: in the key, and for a small dot.
function M.ring(bb, x, y, r, edge)
    r = size_of("city", r)
    bb:paintCircle(x, y, r + (edge or 0), WHITE)
    ring(bb, x, y, r, math.max(2, math.floor(r * 0.2 + 0.5)))
end

-- A grey dot: an area whose name has no room.
function M.spot(bb, x, y, r, edge)
    r = size_of("town", r)
    bb:paintCircle(x, y, r + edge, WHITE)
    bb:paintCircle(x, y, r, Blitbuffer.COLOR_DARK_GRAY)
end

return M
