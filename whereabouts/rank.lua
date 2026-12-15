-- Orders ambiguous place candidates using the places already in the book.
-- Pure Lua 5.1.
local geo = require("whereabouts/geo")

local rank = {}

local function median(t)
    table.sort(t)
    local n = #t
    if n % 2 == 1 then return t[(n + 1) / 2] end
    return (t[n / 2] + t[n / 2 + 1]) / 2
end

function rank.context(places)
    local ctx = { countries = {}, center = nil, n = 0 }
    local lats, lons = {}, {}
    for _, p in ipairs(places or {}) do
        -- A place of a fictional world has no position yet.
        if p.lat and p.lon then
            ctx.n = ctx.n + 1
            if p.country then
                ctx.countries[p.country] = (ctx.countries[p.country] or 0) + 1
            end
            lats[#lats + 1] = p.lat
            lons[#lons + 1] = p.lon
        end
    end
    if ctx.n > 0 then
        ctx.center = { median(lats), median(lons) }
    end
    return ctx
end

-- The row is under the place's own name, or is a country or very big city
-- under any of its names ("China" for the People's Republic of China,
-- "Saigon" for Ho Chi Minh City).
rank.NAMED_MIN_POPULATION = 2000000
function rank.named(place)
    return place.is_primary == 1 or place.fcode == "PCLI"
        or (place.kind == "town" and (place.population or 0) >= rank.NAMED_MIN_POPULATION)
end

-- Big enough to name without a place cue: a country, state, capital, state
-- capital, or 100,000 people or more (see rank.named).
rank.STRONG_MIN_POPULATION = 100000
local STRONG_FCODES = { PCLI = true, ADM1 = true, PPLC = true, PPLA = true }
function rank.strong(place)
    return rank.named(place) and (STRONG_FCODES[place.fcode] == true
        or (place.population or 0) >= rank.STRONG_MIN_POPULATION)
end

-- Well known enough to pin outside the book's own countries: a country, a
-- capital, or 500,000 people or more.
rank.FAMOUS_MIN_POPULATION = 500000
function rank.famous(place)
    return rank.named(place) and (place.fcode == "PCLI" or place.fcode == "PPLC"
        or ((place.kind == "town" or place.fcode == "ADM1")
            and (place.population or 0) >= rank.FAMOUS_MIN_POPULATION))
end

-- ctx.main (optional): the book's own countries, which count for a lot.
function rank.score(place, ctx)
    local s = math.log10((place.population or 0) + 1)
    if place.is_primary == 1 then s = s + 1 end
    local f = place.fcode
    if f == "PPLC" or f == "PCLI" or f == "ADM1" then s = s + 1 end
    if ctx.main and ctx.main[place.country] then s = s + 4 end
    if ctx.n > 0 then
        s = s + 3 * (ctx.countries[place.country] or 0) / ctx.n
    end
    if ctx.center then
        s = s + 4 * math.exp(-geo.distance_km(place.lat, place.lon,
            ctx.center[1], ctx.center[2]) / 500)
    end
    return s
end

function rank.sort(places, ctx)
    local scores = {}
    for _, p in ipairs(places) do scores[p] = rank.score(p, ctx) end
    table.sort(places, function(a, b)
        if scores[a] ~= scores[b] then return scores[a] > scores[b] end
        return a.id < b.id
    end)
    return places
end

-- Whether the first of a sorted list is clearly the best: every other place
-- is far behind in score or far smaller. The town and the province of one
-- name are in the same spot, so it does not matter which of them opens; and a
-- place only also known by the name is no rival to one that bears it.
rank.CLEAR_LEAD, rank.CLEAR_TIMES, rank.SAME_SPOT_KM = 2, 10, 60
function rank.clear(list, ctx)
    local top = list[1]
    if not top then return false end
    for i = 2, #list do
        local r = list[i]
        local rival = (r.is_primary == 1 or top.is_primary ~= 1)
            and geo.distance_km(top.lat, top.lon, r.lat, r.lon) > rank.SAME_SPOT_KM
        if rival and rank.score(top, ctx) - rank.score(r, ctx) < rank.CLEAR_LEAD
            and (top.population or 0) < rank.CLEAR_TIMES * math.max(r.population or 0, 1) then return false end
    end
    return true
end

-- Offline scan precision. A single-word name found on the page counts as a
-- place only through a row that is the place's primary name AND is notable:
-- population >= 20000, a capital/major division/country, a historic site,
-- fort or battlefield, or in a country the book already mentions.
local PAGE_FCODES = { PPLC = true, PPLA = true, PPLA2 = true, ADM1 = true, PCLI = true }
local PAGE_KINDS = { historic = true, fort = true, battlefield = true }
rank.PAGE_MIN_POPULATION = 20000

function rank.page_worthy(place, countries)
    if place.is_primary ~= 1 then return false end
    return (place.population or 0) >= rank.PAGE_MIN_POPULATION
        or PAGE_FCODES[place.fcode] == true
        or PAGE_KINDS[place.kind] == true
        or (place.country ~= nil and countries ~= nil and countries[place.country] ~= nil)
end

rank.STRICT_MIN_POPULATION = 100000

-- Strict: only large places or notable kinds, never by country.
local function strict_worthy(place)
    if place.is_primary ~= 1 then return false end
    return (place.population or 0) >= rank.STRICT_MIN_POPULATION
        or PAGE_FCODES[place.fcode] == true
        or PAGE_KINDS[place.kind] == true
end

-- The rows of a single-word page match that may be pinned (may be empty).
-- level: "strict", "normal" (default) or "loose" (any primary-name row).
function rank.page_candidates(rows, countries, level)
    local test
    if level == "strict" then
        test = strict_worthy
    elseif level == "loose" then
        test = function(r) return r.is_primary == 1 end
    else
        test = function(r) return rank.page_worthy(r, countries) end
    end
    local out = {}
    for _, r in ipairs(rows) do
        if test(r) then out[#out + 1] = r end
    end
    return out
end

-- The place meant when the text names its region right beside it ("Bangor,
-- Maine"; "Paris (France)"). Returns the row when exactly one fits and every
-- time text has the name it says so; otherwise nil and, as a hint for a list,
-- the one row that fits where a region is given. A name that is itself a
-- country or state is never sure: "Kansas, Oklahoma and Texas" is a list.
function rank.named_region(rows, name, text, fold)
    local pattern = "%f[%w\128-\255]" .. name:gsub("%p", "%%%0") .. "%f[^%w\128-\255]"
    local fit, bare = nil, false
    local from, to = text:find(pattern)
    while from do
        local beside = text:sub(to + 1, to + 80):match("^%s*[,%(]%s*(.+)$")
        local words, found = {}, {}
        for w in (beside or ""):gmatch("[^%s,%.;:%)%(]+[,%.;:%)%(]*") do
            words[#words + 1] = w
            if #words == 4 or w:find("[,%.;:%)%(]$") then break end
        end
        for n = #words, 1, -1 do
            local region = fold(table.concat(words, " ", 1, n))
            for _, r in ipairs(rows) do
                if region ~= "" and (fold(r.admin1 or "") == region or fold(r.country_name or "") == region) then
                    found[#found + 1] = r
                end
            end
            if found[1] then break end
        end
        if not found[1] then bare = true
        elseif found[2] or (fit and fit ~= found[1]) then return nil
        else fit = found[1] end
        from, to = text:find(pattern, to + 1)
    end
    for _, r in ipairs(rows) do
        if (r.fcode == "ADM1" or r.fcode == "PCLI") and fold(r.name or "") == fold(name) then bare = true end
    end
    if bare then return nil, fit end
    return fit, fit
end

return rank
