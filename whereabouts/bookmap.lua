-- Which pins a map shows, and where. A book has the world map ("world") and up
-- to bookdata.MAX_MAPS of its own pictures ("m1", "m2", ...). On the world map
-- only places with a real position show; on a book map only places with a spot
-- on it, at their picture position (picgeo.lua). Saved places are never changed.
-- Pure Lua 5.1.
local bookdata = require("whereabouts/bookdata")
local picgeo = require("whereabouts/picgeo")

local bookmap = {}

bookmap.WORLD = "world"

-- Map ids whose picture could not be read this session: left out of the choice.
bookmap.skip = {}

function bookmap.active(D)
    return #bookdata.maps(D) > 0
end

local function is_world(map_id)
    return map_id == nil or map_id == bookmap.WORLD
end

-- lon, lat where place goes on map_id (nil or "world": the world map), or nil.
function bookmap.position(D, place, map_id)
    if is_world(map_id) then
        if place.lat and place.lon then return place.lon, place.lat end
        return nil
    end
    local m = bookdata.map(D, map_id)
    local s = m and bookdata.spot(D, place, map_id)
    if not s then return nil end
    return picgeo.to_lonlat(s.u, s.v, m.w, m.h)
end

-- pins as map_id shows them. On a book map each pin is a copy whose place reads
-- through to the saved one (key, name, ...) with its own position.
function bookmap.pins(D, pins, map_id)
    local out = {}
    for _, pin in ipairs(pins) do
        local lon, lat = bookmap.position(D, pin.place, map_id)
        if lon then
            if not is_world(map_id) then
                local s = bookdata.spot(D, pin.place, map_id)
                local copy = {}
                for k, v in pairs(pin) do copy[k] = v end
                copy.place = setmetatable({ lon = lon, lat = lat, on_book_map = true, map = map_id,
                    approximate = s.how == "near" }, { __index = pin.place })
                pin = copy
            end
            out[#out + 1] = pin
        end
    end
    return out
end

-- What the choice of maps needs to know, worked out once per call: how many
-- places each map draws, its place in the list, and comparisons made so far.
local function context(D)
    local ctx = { n = {}, order = {}, cache = {} }
    for i, m in ipairs(bookdata.maps(D)) do ctx.order[m.id] = i end
    for _, p in pairs(D.places) do
        for id, s in pairs(type(p.spots) == "table" and p.spots or {}) do
            if s.how == "drawn" then ctx.n[id] = (ctx.n[id] or 0) + 1 end
        end
    end
    return ctx
end

local function distance(s1, s2, m)
    local dx, dy = (s1.u - s2.u) * m.w, (s1.v - s2.v) * m.h
    return math.sqrt(dx * dx + dy * dy) / math.max(m.w, m.h, 1)
end

-- True when map a shows the land closer up than map b: places both draw are
-- farther apart on it. Without two such places, the map drawing fewer places
-- counts as closer; then the one chosen first.
local function closer(D, ctx, a, b)
    local key = a .. "|" .. b
    if ctx.cache[key] ~= nil then return ctx.cache[key] end
    local ma, mb = bookdata.map(D, a), bookdata.map(D, b)
    local shared = {}
    for k, p in pairs(D.places) do
        local sa, sb = bookdata.spot(D, p, a), bookdata.spot(D, p, b)
        if sa and sb and sa.how == "drawn" and sb.how == "drawn" then shared[#shared + 1] = { k = k, a = sa, b = sb } end
    end
    table.sort(shared, function(x, y) return x.k < y.k end)
    local da, db = 0, 0
    for i = 2, #shared do
        da = da + distance(shared[i - 1].a, shared[i].a, ma)
        db = db + distance(shared[i - 1].b, shared[i].b, mb)
    end
    local result
    if math.abs(da - db) > 1e-9 then
        result = da > db
    elseif (ctx.n[a] or 0) ~= (ctx.n[b] or 0) then
        result = (ctx.n[a] or 0) < (ctx.n[b] or 0)
    else
        result = (ctx.order[a] or 0) < (ctx.order[b] or 0)
    end
    ctx.cache[key], ctx.cache[b .. "|" .. a] = result, not result
    return result
end

-- The maps that can show place, best first: book maps that draw it (close-up
-- first), the world map for a real position, book maps that put it near
-- another place, the world map for an approximate position.
function bookmap.maps_of(D, place, ctx)
    ctx = ctx or context(D)
    local drawn, near = {}, {}
    for _i, m in ipairs(bookdata.maps(D)) do
        local s = not bookmap.skip[m.id] and bookdata.spot(D, place, m.id)
        if s and s.how == "drawn" then
            drawn[#drawn + 1] = m.id
        elseif s then
            near[#near + 1] = m.id
        end
    end
    local out = {}
    -- Closest first; picked one at a time, so the comparison need not be a strict order.
    while #drawn > 0 do
        local best = 1
        for i = 2, #drawn do if closer(D, ctx, drawn[i], drawn[best]) then best = i end end
        out[#out + 1] = table.remove(drawn, best)
    end
    local world = place.lat and place.lon
    if world and not place.approximate then out[#out + 1] = bookmap.WORLD end
    for _i, id in ipairs(near) do out[#out + 1] = id end
    if world and place.approximate then out[#out + 1] = bookmap.WORLD end
    return out
end

function bookmap.home(D, place, ctx)
    return bookmap.maps_of(D, place, ctx)[1]
end

-- The map the reader wants the book to open on (its default map), or nil: automatic.
-- One since removed, or that cannot be read, counts as automatic.
function bookmap.first(D)
    local id = D.first_map
    if not id or not bookmap.active(D) then return nil end
    if id == bookmap.WORLD or bookdata.map(D, id) and not bookmap.skip[id] then return id end
    return nil
end

-- The map most of pins live on. Ties: current, then the world map unless the
-- book is set in a fictional world, then the first book map.
function bookmap.choose(D, pins, current, kind)
    local ctx = context(D)
    local votes, best = {}, 0
    for _, pin in ipairs(pins) do
        local id = bookmap.home(D, pin.place, ctx)
        if id then
            votes[id] = (votes[id] or 0) + 1
            best = math.max(best, votes[id])
        end
    end
    local function top(id) return (votes[id] or 0) == best end
    local usable = function(id)
        return is_world(id) or (bookdata.map(D, id) and not bookmap.skip[id])
    end
    if current and usable(current) and top(current) then return current end
    if kind ~= "invented" and top(bookmap.WORLD) then return bookmap.WORLD end
    for _, m in ipairs(bookdata.maps(D)) do
        if not bookmap.skip[m.id] and top(m.id) then return m.id end
    end
    return bookmap.WORLD
end

-- On map_id, the book's places that are not on it, by name.
function bookmap.not_on_map_pins(D, map_id)
    local out = {}
    if is_world(map_id) then return out end
    for _, p in pairs(D.places) do
        if not bookmap.position(D, p, map_id) then out[#out + 1] = { place = p, count = 0, label = p.name } end
    end
    table.sort(out, function(a, b) return (a.place.name or "") < (b.place.name or "") end)
    return out
end

return bookmap
