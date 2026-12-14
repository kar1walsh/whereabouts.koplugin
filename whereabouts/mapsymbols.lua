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

-- Half the size of a marker drawn for a pin of radius r.
function M.radius(symbol, r)
    return math.max(2, math.floor(r * (SIZE[symbol] or 1) + 0.5))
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

-- A marker centred on (x, y) for a pin of radius r, with a white edge. Hollow:
-- its spot is approximate.
function M.draw(bb, symbol, x, y, r, edge, hollow)
    r = M.radius(symbol, r)
    if SHAPES[symbol] then
        fill(bb, symbol, x, y, r, WHITE, edge)
        fill(bb, symbol, x, y, r, BLACK, 0)
        if hollow and symbol == "historic" then
            local w = math.floor(r * 0.7)
            bb:paintRect(x - w, y - math.floor(r * 0.2), 2 * w, math.floor(r * 0.9), WHITE)
        elseif hollow then
            fill(bb, symbol, x, symbol == "nature" and y + math.floor(r * 0.15) or y, math.max(1, math.floor(r * 0.5)), WHITE, 0)
        end
        return
    end
    bb:paintCircle(x, y, r + edge, WHITE)
    bb:paintCircle(x, y, r, BLACK)
    if symbol == "city" then
        bb:paintCircle(x, y, math.floor(r * 0.7), WHITE)
        if not hollow then bb:paintCircle(x, y, math.max(1, math.floor(r * 0.42)), BLACK) end
    elseif hollow then
        bb:paintCircle(x, y, math.max(1, math.floor(r * 0.5)), WHITE)
    end
end

-- A grey dot: an area whose name has no room.
function M.spot(bb, x, y, r, edge)
    r = M.radius("town", r)
    bb:paintCircle(x, y, r + edge, WHITE)
    bb:paintCircle(x, y, r, Blitbuffer.COLOR_DARK_GRAY)
end

return M
