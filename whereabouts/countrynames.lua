-- Country names for the world map. The map pack prints too few of them, in the same
-- letters as its cities; this finds a clear spot for each country in view.
-- Pure Lua: mapwidget.lua measures and draws the names.
local geo = require("whereabouts/geo")
local M = {}
M.__index = M

local FINE, COARSE = 8, 12 -- the screen is looked at in squares of this many pixels, the fine ones up to
local FINE_ZOOM = 3 --   this zoom, where countries are small
local TRIES = 60 -- spots tried for one name
local GLIMPSE = 0.02 -- less of a country than this, in a corner of the screen, is not named
local WORLD_ZOOM = 2 -- the whole world is on the screen
local ALL_ZOOM = 6 -- from here on even the smallest countries are named
local FAR_PART = 0.15 -- a part smaller than this share of the biggest is no place for the name
local TERRITORY_ZOOM = 4 -- from here on small territories of other countries are named too

function M.new(data)
    return setmetatable({ data = data, rows = {} }, M)
end

-- Row y of the grid as a string: one byte, the country's number, for each cell.
function M:_row(y)
    local row = self.rows[y]
    if not row then
        local parts = {}
        for id, n in self.data.rows[y + 1]:gmatch("(%d+) (%d+)") do
            parts[#parts + 1] = string.char(tonumber(id)):rep(tonumber(n))
        end
        row = table.concat(parts)
        self.rows[y] = row
    end
    return row
end

-- Whether every square of the grid within reach of lat, lon is in a country:
-- about 40 km a square at the equator, less further north and south.
function M:inland(lat, lon, reach)
    local size = self.data.size
    local x, y = geo.project(lon, lat, math.log(size / geo.TILE) / math.log(2))
    x, y = math.floor(x), math.floor(y)
    for dy = -reach, reach do
        local yy = y + dy
        if yy < 0 or yy >= size then return false end
        local row = self:_row(yy)
        for dx = -reach, reach do
            local id = row:byte((x + dx) % size + 1)
            if not id or id == 0 then return false end
        end
    end
    return true
end

-- The names printed at zoom z: { x, y, w, h, id, sx, sy }, in world pixels; id is the
-- country's number, 0 for a city, -1 for something else; sx, sy: where the picture
-- countrydata.png has the map under it, if it has.
function M:_printed(z)
    if not self.names then
        self.names = {}
        local data, sx, sy = self.data, 0, 0
        for zoom = 0, 9 do
            local text = data.names[zoom]
            local list = {}
            for x, y, w, h, id in (text or ""):gmatch("(-?%d+) (-?%d+) (%d+) (%d+) (-?%d+)") do
                w = tonumber(w)
                local name = { x = tonumber(x), y = tonumber(y), w = w, h = tonumber(h), id = tonumber(id) }
                if zoom <= data.sheet_zoom then
                    if sx + w > data.sheet_w then sx, sy = 0, sy + data.sheet_row end
                    name.sx, name.sy = sx, sy
                    sx = sx + w
                end
                list[#list + 1] = name
            end
            if text then self.names[zoom] = list end
        end
    end
    return self.names[z]
end

local function overlaps(a, b)
    return a.x < b.x + b.w and b.x < a.x + a.w and a.y < b.y + b.h and b.y < a.y + a.h
end

local function clear_of(box, boxes)
    for i = 1, #boxes do
        if overlaps(box, boxes[i]) then return false end
    end
    return true
end

-- view = { left, top, w, h, z, base, grown }: the screen's top left corner in world pixels;
--   the map on it is that of zoom base, times grown (z and 1 when not given).
-- opts.measure(name, style) -> w, h: size of a name. style: "wide", with room between its
--   letters; "normal"; "small", for a country with no room for more.
-- opts.boxes: { x, y, w, h } on the screen to stay clear of.
-- opts.skip: { [ISO code] = true } for countries named already.
-- opts.names: { [ISO code] = name } for countries to go by another name ("Siam").
-- opts.printed_at(box) -> bool: something is printed there; asked where the data has no names.
-- Returns the names to draw, { name, code, x, y, w, h, style }, and the printed names to take off
-- the map, { x, y, w, h, sx, sy, sw, sh }: those of countries, which would be taken for cities, and
-- a lesser city where a big country had no other room.
function M:place(view, opts)
    local z, w, h = view.z, view.w, view.h
    local STEP = z <= FINE_ZOOM and FINE or COARSE
    local world = geo.TILE * 2 ^ z
    local size, countries = self.data.size, self.data.countries
    local f = size / world
    local floor = math.floor

    local function country_at(x, y)
        local cy = floor((view.top + y) * f)
        if cy < 0 or cy >= size then return 0 end
        return self:_row(cy):byte(floor((view.left + x) * f) % size + 1)
    end

    -- Where each country is on the screen.
    local seen, order = {}, {}
    for y = floor(STEP / 2), h - 1, STEP do
        for x = floor(STEP / 2), w - 1, STEP do
            local id = country_at(x, y)
            if id ~= 0 then
                local s = seen[id]
                if not s then
                    s = { id = id, n = 0, sx = 0, sy = 0 }
                    seen[id] = s
                    order[#order + 1] = s
                end
                s.n = s.n + 1
                s.sx, s.sy = s.sx + x, s.sy + y
                s[2 * s.n - 1], s[2 * s.n] = x, y
            end
        end
    end
    -- Its usual spot.
    for id, c in ipairs(countries) do
        local px, py = geo.project(c[3], c[4], z)
        local x, y = floor(px - view.left + 0.5), floor(py - view.top + 0.5)
        x = x - floor(x / world) * world
        if x < w and y >= 0 and y < h then
            local s = seen[id]
            if not s then
                s = { id = id, n = 0, sx = 0, sy = 0 }
                seen[id] = s
                order[#order + 1] = s
            end
            s.x, s.y = x, y
        end
    end
    table.sort(order, function(a, b)
        if a.n ~= b.n then return a.n > b.n end
        return a.id < b.id
    end)

    -- What to stay clear of: the caller's boxes and the cities on the map.
    local boxes, cities, off = {}, {}, {}
    for i, box in ipairs(opts.boxes or {}) do boxes[i] = box end
    local base, grown = view.base or z, view.grown or 1
    local printed = self:_printed(base)
    for i, n in ipairs(printed or {}) do
        local y, nw, nh = n.y * grown - view.top, n.w * grown, n.h * grown
        if y < h and y + nh > 0 then
            local x = n.x * grown - view.left
            x = x - floor((x + nw) / world) * world
            while x < w do
                local box = { x = x, y = y, w = nw, h = nh, sx = n.sx, sy = n.sy, sw = n.w, sh = n.h, rank = i / #printed }
                local list = n.id == 0 and cities or off
                list[#list + 1] = box
                x = x + world
            end
        end
    end

    local out = {}
    local skip = opts.skip or {}

    -- Leaves out the squares of far, small parts: France is not on Réunion.
    local function main_parts(s)
        local at, part, sizes, biggest = {}, {}, {}, 0
        for i = 1, s.n do at[s[2 * i] * w + s[2 * i - 1]] = i end
        for i = 1, s.n do
            if not part[i] then
                local id, stack, n = #sizes + 1, { i }, 0
                part[i] = id
                while #stack > 0 do
                    local j = table.remove(stack)
                    n = n + 1
                    for dy = -STEP, STEP, STEP do
                        for dx = -STEP, STEP, STEP do
                            local x = s[2 * j - 1] + dx
                            local k = x >= 0 and x < w and at[(s[2 * j] + dy) * w + x]
                            if k and not part[k] then
                                part[k] = id
                                stack[#stack + 1] = k
                            end
                        end
                    end
                end
                sizes[id] = n
                biggest = math.max(biggest, n)
            end
        end
        local spots = {}
        for i = 1, s.n do
            if sizes[part[i]] >= biggest * FAR_PART then spots[#spots + 1] = { s[2 * i - 1], s[2 * i] } end
        end
        return spots
    end

    -- How much of a name lies on other countries, from 0 to 1.
    local function abroad(id, box)
        local n = 0
        for i = 0, 8 do
            local at = country_at(box.x + (box.w - 1) * i / 8, box.y + box.h / 2)
            if at ~= 0 and at ~= id then n = n + 1 end
        end
        return n / 9
    end

    -- The cities under box, and how much they would be missed.
    local function under(box)
        local list, cost = {}, 0
        for _, city in ipairs(cities) do
            if overlaps(box, city) then
                list[#list + 1] = city
                cost = cost + 2 - city.rank
            end
        end
        return list, cost
    end

    -- over_cities: one may make way.
    local function find(s, name, style, over_cities)
        local tw, th = opts.measure(name, style)
        local area = s.n * STEP * STEP
        local wide = style == "wide"
        if wide and area < 2 * tw * th or over_cities and area < 2 * tw * th then return end
        -- The smallest islands have small letters until they are looked at closely, and so has
        -- every country on the whole world, to fit more of them.
        if style == "normal" and (z <= WORLD_ZOOM or area < tw * th / 8 and z < ALL_ZOOM) then return end
        -- How far the name may lie on the neighbours: not at all for a country too small
        -- to see, which leaves islands; a little for a big one.
        local most = 0.12
        if area < tw * th / 4 then most = z < ALL_ZOOM and 0 or 0.5
        elseif area < 2 * tw * th then most = 0.35 end
        if style == "small" then most = math.max(most, area < tw * th / 4 and 0 or 0.2) end
        if wide then most = 0 end
        local tx, ty = s.x, s.y
        if not tx then tx, ty = s.sx / s.n, s.sy / s.n end
        local spots = { { tx, ty, 0 } }
        s.spots = s.spots or main_parts(s)
        for _, spot in ipairs(s.spots) do
            local x, y = spot[1], spot[2]
            local dx, dy = x - tx, 2 * (y - ty)
            spots[#spots + 1] = { x, y, dx * dx + dy * dy }
        end
        if area < 4 * tw * th then
            for _, dy in ipairs({ -1, 1 }) do spots[#spots + 1] = { tx, ty + dy * th, 1e6 } end
        end
        table.sort(spots, function(a, b) return a[3] < b[3] end)
        local spare
        local stride = math.max(1, #spots / TRIES)
        local at = 1
        while at <= #spots do
            local spot = spots[floor(at)]
            local box = { x = floor(spot[1] - tw / 2), y = floor(spot[2] - th / 2), w = tw, h = th }
            if box.x >= 0 and box.x + tw <= w and box.y >= 0 and box.y + th <= h and clear_of(box, boxes)
                    and (over_cities or clear_of(box, cities))
                    and (printed or not opts.printed_at or not opts.printed_at(box)) then
                local over = abroad(s.id, box)
                if over_cities then
                    local list, cost = under(box)
                    if #list == 1 and over <= most and (not spare or cost < spare.cost) then
                        box.cities, box.cost = list, cost
                        spare = box
                    end
                elseif over == 0 and country_at(box.x, box.y + th / 2) == s.id and country_at(box.x + tw - 1, box.y + th / 2) == s.id then
                    return box
                -- Lettering with room between is for names that fit inside their country.
                elseif not wide and over <= most and (not spare or over < spare.over - 0.2) then
                    box.over = over
                    spare = box
                end
            end
            at = at + stride
        end
        return spare
    end

    for _, s in ipairs(order) do
        local c = countries[s.id]
        local territory = c[6] and z < TERRITORY_ZOOM and s.n * STEP * STEP < 2880
        -- A far island or a bit of coast at the edge is not the country.
        local seen_px = s.n * STEP * STEP
        local glimpse = not s.x and seen_px < GLIMPSE * c[5] / (f * f) and seen_px < w * h / 10
        if not skip[c[2]] and not territory and not glimpse then
            local box, style
            local name = opts.names and opts.names[c[2]] or c[1]
            for _, try in ipairs({ { "wide" }, { "normal" }, { "small" }, { "normal", true }, { "small", true } }) do
                if not try[2] or base <= self.data.sheet_zoom then
                    style = try[1]
                    box = find(s, name, style, try[2])
                    if box then break end
                end
            end
            if box then
                for _, city in ipairs(box.cities or {}) do
                    off[#off + 1] = city
                    for i = #cities, 1, -1 do
                        if cities[i] == city then table.remove(cities, i) end
                    end
                end
                box.name, box.code, box.style = name, c[2], style
                boxes[#boxes + 1] = box
                out[#out + 1] = box
            end
        end
    end
    return out, off
end

return M
