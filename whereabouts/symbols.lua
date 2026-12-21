-- What sort of place a pin is, for how the map shows it. Pure Lua 5.1.
-- Areas are a name with no marker: "country", "region" (islands too) and
-- "water" (seas and lakes). The rest have a marker: "capital", "city",
-- "town", "nature", "historic", "river" and "other".
local symbols = {}

symbols.CITY = 100000 -- people today
symbols.AREA = { country = true, region = true, water = true }
-- The markers, in the order of the key.
symbols.ORDER = { "capital", "city", "town", "nature", "historic", "river", "other" }
-- What the reader may make a place the map calls "other" (Change Symbol).
symbols.READER = { capital = true, city = true, town = true, nature = true, historic = true, river = true, other = true }

-- Codes of the offline map that say more than its kinds.
local BY_CODE = { VAL = "nature", CAPE = "nature", BAY = "water", GULF = "water" }
-- Kinds of the offline map, and the types Gemini gives.
local BY_KIND = {
    country = "country", region = "region", island = "region", lake = "water", river = "river",
    mountain = "nature", pass = "nature", historic = "historic", mission = "historic", fort = "historic",
    town = "town",
}
-- A place without either: the last word of its name, or the first.
local BY_WORD = {
    sea = "water", ocean = "water", gulf = "water", bay = "water", lake = "water", strait = "water", straits = "water",
    channel = "water", narrow = "water", narrows = "water",
    river = "river", creek = "river", fork = "river",
    valley = "nature", mountain = "nature", mountains = "nature", mount = "nature", hill = "nature", hills = "nature",
    ridge = "nature", pass = "nature", canyon = "nature", peak = "nature", desert = "region",
    island = "region", islands = "region", peninsula = "region", highlands = "region", province = "region",
    asia = "region", africa = "region", europe = "region",
    fort = "historic", castle = "historic", citadel = "historic",
}

local function by_name(name)
    name = (name or ""):lower():match("^[^,%(]*")
    local last = BY_WORD[name:match("(%a+)%s*$") or ""]
    if last then return last end
    local first = name:match("^(%a+)%s+%a")
    -- "Lake Como", "Mount Sinai", "Gulf of Mexico", "Fort Smith".
    if first == "lake" or first == "mount" or first == "fort" or first == "gulf" or first == "bay"
        or first == "strait" or first == "straits" then
        return BY_WORD[first]
    end
end

local function historic_park(name)
    return (name:find("Histor") or name:find("Fort") or name:find("Monument") or name:find("Battle")) ~= nil
end

-- row: the place in the offline map ({ fcode, population }), or nil. capitals:
-- { [key] = true }, those of the book's time, or nil for those of today. label:
-- what the book calls it.
function symbols.of(place, row, capitals, label)
    local code = row and row.fcode
    local sort = BY_CODE[code] or BY_KIND[place.type or place.kind] or by_name(place.name) or by_name(label) or "other"
    -- The offline map counts parks as historic; many are only nature.
    if code == "PRK" and not historic_park(place.name or "") then sort = "nature" end
    -- Gemini calls an ocean a region.
    if sort == "region" and place.ai and (by_name(place.name) == "water" or (place.name or ""):find("%a Passage$")) then sort = "water" end
    -- A city that is a province of its own: "Da Nang City".
    if sort == "region" and code == "ADM1" and (place.name or ""):find("%f[%a]City%f[%A]") then sort = "town" end
    if sort == "town" or sort == "other" then
        local capital
        if capitals then capital = capitals[place.key] else capital = code == "PPLC" end
        if capital then return "capital" end
    end
    if sort == "town" and code ~= "PPLX" and (row and row.population or 0) >= symbols.CITY then return "city" end
    return sort
end

return symbols
