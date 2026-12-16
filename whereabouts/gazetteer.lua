-- Place-name lookup over places.sqlite, keyed by folded name (see fold.lua).
local M = {}

local CACHE_MAX = 2000

-- Prefix of errors raised by a failing places.sqlite query, so callers can
-- tell a damaged pack from a bug.
M.DB_ERROR = "whereabouts: places database error: "

function M.is_db_error(err)
    return type(err) == "string" and err:find(M.DB_ERROR, 1, true) ~= nil
end

local SQL = "SELECT p.id AS id, p.name AS name, p.lat AS lat, p.lon AS lon, "
    .. "p.country AS country, p.country_name AS country_name, p.admin1 AS admin1, "
    .. "p.fcode AS fcode, p.kind AS kind, p.population AS population, "
    .. "n.is_primary AS is_primary "
    .. "FROM names n JOIN places_v p ON p.id = n.place_id WHERE n.norm = ?"

local Gazetteer = {}
Gazetteer.__index = Gazetteer

function M.new(pack)
    return setmetatable({ pack = pack, cache = {}, count = 0 }, Gazetteer)
end

local COUNTRY_SQL = "SELECT p.id AS id, p.name AS name, p.lat AS lat, p.lon AS lon, "
    .. "p.country AS country, p.country_name AS country_name, p.admin1 AS admin1, "
    .. "p.fcode AS fcode, p.kind AS kind, p.population AS population, 0 AS is_primary "
    .. "FROM places_v p WHERE p.country = ? AND p.fcode = 'PCLI'"

-- Countries by their short name ("philippines"), which the pack may hold
-- only in a longer form ("Republic of the Philippines").
function Gazetteer:country_code(norm)
    if not self.countries then
        self.countries = {}
        local fold = self.pack.fold and self.pack.fold.fold
        local ok, rows = pcall(self.pack.places_db.rows, self.pack.places_db, "SELECT code, name FROM countries")
        if ok and fold then
            for _, r in ipairs(rows) do
                local n = fold(r.name or "")
                if n ~= "" then self.countries[n] = r.code end
            end
        end
    end
    return self.countries[norm]
end

function Gazetteer:lookup(norm)
    local hit = self.cache[norm]
    if hit then return hit end
    local ok, rows = pcall(self.pack.places_db.rows, self.pack.places_db, SQL, norm)
    if not ok then error(M.DB_ERROR .. tostring(rows), 0) end
    local code = self:country_code(norm)
    if code then
        local have = false
        for _, r in ipairs(rows) do
            if r.fcode == "PCLI" and r.country == code then have = true end
        end
        if not have then
            local ok2, extra = pcall(self.pack.places_db.rows, self.pack.places_db, COUNTRY_SQL, code)
            if not ok2 then error(M.DB_ERROR .. tostring(extra), 0) end
            for _, r in ipairs(extra) do rows[#rows + 1] = r end
        end
    end
    if self.count >= CACHE_MAX then
        self.cache, self.count = {}, 0
    end
    self.cache[norm] = rows
    self.count = self.count + 1
    return rows
end

-- Towns whose name goes on after norm, two words or more: "east glacier" finds
-- East Glacier Park. Only those with people in them: creeks, monuments and lost
-- towns are called after everything. None when a place has
-- just that name. Never their own name, so is_primary is 0.
local START_SQL = SQL:gsub("n%.norm = %?", "n.norm >= ? AND n.norm < ?")
    .. " AND p.kind = 'town' AND p.population > 0 LIMIT 40"
function Gazetteer:lookup_start(norm)
    if not norm:find(" ", 1, true) or self:has(norm) then return {} end
    -- "!" is the character after the space.
    local ok, rows = pcall(self.pack.places_db.rows, self.pack.places_db, START_SQL, norm .. " ", norm .. "!")
    if not ok then error(M.DB_ERROR .. tostring(rows), 0) end
    local out, seen = {}, {}
    for _, r in ipairs(rows) do
        if not seen[r.id] then
            seen[r.id], r.is_primary = true, 0
            out[#out + 1] = r
        end
    end
    return out
end

function Gazetteer:has(norm)
    return #self:lookup(norm) > 0
end

-- Tries norm, then common geographic prefixes/suffixes ("liffey" -> "river liffey").
function Gazetteer:lookup_loose(norm)
    local variants = {
        norm,
        "river " .. norm,
        norm .. " river",
        "mount " .. norm,
        norm .. " mountains",
        "fort " .. norm,
        "lake " .. norm,
        norm .. " lake",
    }
    for _, v in ipairs(variants) do
        local rows = self:lookup(v)
        if #rows > 0 then return rows, v end
    end
    return {}, norm
end

-- Rivers named by one word: "pecos" finds the Pecos River. For "the
-- Pecos", where the word alone names a town. (Mountains and lakes are left
-- out: "the Buckhorn" is a saloon, a range is plural, "the Wichitas".)
function Gazetteer:lookup_features(norm)
    for _, v in ipairs({ "river " .. norm, norm .. " river" }) do
        local rows = {}
        for _, r in ipairs(self:lookup(v)) do
            if r.kind == "river" then rows[#rows + 1] = r end
        end
        if #rows > 0 then return rows end
    end
    return {}
end

-- Towns a book may call by less than their name: "dodge" finds Dodge City.
function Gazetteer:lookup_city(norm)
    local rows = {}
    for _, r in ipairs(self:lookup(norm .. " city")) do
        if r.kind == "town" and r.is_primary == 1 then rows[#rows + 1] = r end
    end
    return rows
end

-- { [id] = { fcode, population } } of these places, those not there left out.
function Gazetteer:details(ids)
    self.known = self.known or {}
    local missing = {}
    for _, id in ipairs(ids) do
        if self.known[id] == nil then
            self.known[id] = false
            missing[#missing + 1] = string.format("%d", id)
        end
    end
    for from = 1, #missing, 200 do
        local rows = self.pack.places_db:rows("SELECT id, fcode, population FROM places WHERE id IN ("
            .. table.concat(missing, ",", from, math.min(from + 199, #missing)) .. ")")
        for _, r in ipairs(rows) do self.known[r.id] = r end
    end
    local out = {}
    for _, id in ipairs(ids) do out[id] = self.known[id] or nil end
    return out
end

function Gazetteer:max_words()
    return self.pack.manifest.max_name_words
end

return M
