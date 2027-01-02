-- Checks Gemini's records against the text that was sent, finds each place's
-- position, and saves the result as the book's AI layer. The reader's own
-- choices and removals always win; offline guesses are never touched.
-- Pure Lua 5.1.
local bookdata = require("whereabouts/bookdata")
local evidence = require("whereabouts/evidence")
local fold = require("whereabouts/fold")
local geo = require("whereabouts/geo")
local names_in = require("whereabouts/names_in")
local otherworld = require("whereabouts/otherworld")
local people = require("whereabouts/people")
local rank = require("whereabouts/rank")

local ai_apply = {}

-- How far (km) Gemini's position may be from a database place that is the
-- same one: the middle of a country or river is a matter of opinion.
local NEAR = { country = 2000, region = 600, town = 50 }
local NEAR_OTHER = 300
-- A picked place this many times further off contradicts the position given.
local CONTRADICTS = 4
-- One spot on the map, unlike a mountain range: a listed one further off than
-- NEAR_OTHER is a namesake ("Duck Lake" is also a lake 660 km away).
local ONE_SPOT = { lake = true, pass = true, historic = true, mission = true, fort = true }
-- Rivers are stored as one point, often the mouth: a point on the same river
-- may be this far (km) from it.
local RIVER_LENGTH = 2000

local COMMON
local function common_words()
    if not COMMON then
        COMMON = {}
        for _, w in ipairs(require("whereabouts/common_words")) do COMMON[w] = true end
    end
    return COMMON
end

-- The AI layer, made on first use: a book never scanned with AI has none.
function ai_apply.layer(D)
    local A = D.ai or {}
    D.ai = A
    for _, name in ipairs({ "done", "redo", "partial", "unresolved", "context", "lengths" }) do A[name] = A[name] or {} end
    return A
end

local function has_word(haystack, needle)
    return (" " .. haystack .. " "):find(" " .. needle .. " ", 1, true) ~= nil
end

local function near_limit(row)
    if row.fcode == "PCLI" then return NEAR.country end
    if row.fcode == "ADM1" then return NEAR.region end
    return NEAR[row.kind] or NEAR_OTHER
end

local function distance(row, rec)
    return geo.distance_km(row.lat, row.lon, rec.lat, rec.lon)
end

local function same_country(row, rec)
    return (row.country or "") == "" or row.country == rec.country
end

-- A town across the border from the country given is another town (there are
-- two Nogales, side by side). A river or range may run through both.
local function wrong_side(row, rec)
    return rec.country ~= nil and row.kind == "town" and not same_country(row, rec)
end

-- What to store of a database row. A country found under another of its names
-- goes by its usual one ("Vietnam").
local function plain(row)
    local name = row.name
    if row.fcode == "PCLI" and row.is_primary ~= 1 and (row.country_name or "") ~= "" then name = row.country_name end
    return { id = row.id, name = name, lat = row.lat, lon = row.lon, country = row.country,
        country_name = row.country_name, admin1 = row.admin1, kind = row.kind }
end

-- Whether a row can be the type of place Gemini says it means. Only clear
-- clashes count: "site" and "other" say nothing.
local AREA = { region = true, country = true }
local NATURAL = { river = true, lake = true, mountain = true, pass = true }
local function fits_type(row, rec)
    local t, kind = rec.type, row.kind
    if not t or t == "site" or t == "other" then return true end
    if (t == "river") ~= (kind == "river") then return false end
    if t == "town" then return not (AREA[kind] or NATURAL[kind]) end
    -- A capital can be a district or a state of its own ("Washington, D.C.").
    return kind ~= "town" or (AREA[t] and row.fcode == "PPLC") or false
end

-- The one database row that rec's country and position point to, or nil when
-- they leave any doubt. A city's districts lie on the same spot and can answer
-- to its name too ("Wien Stadt" for Vienna): there, the place whose usual name
-- it is wins over one a little nearer.
local function settle(rows, rec)
    local best, best_km, n = nil, nil, 0
    local usual, usual_km
    for _, row in ipairs(rows) do
        if not fits_type(row, rec) then
            -- another kind of place with the same name
        elseif rec.lat then
            local km = distance(row, rec)
            if km <= near_limit(row) and not wrong_side(row, rec) then
                if not best_km or km < best_km then best, best_km = row, km end
                if row.is_primary == 1 and km <= NEAR.town and (not usual_km or km < usual_km) then
                    usual, usual_km = row, km
                end
            end
        elseif rec.country and same_country(row, rec) then
            best, n = row, n + 1
        end
    end
    if not rec.lat and n ~= 1 then return nil end
    if best and best.is_primary ~= 1 and usual then return usual end
    return best
end

-- The name is the row's own, not just part of it: "brazos" is the Brazos
-- River, though its Double Mountain Fork answers to the name too.
local function own_name(row, norm, fold_name)
    local n = fold_name(row.name or "")
    return n == norm or n == norm .. " river" or n == "river " .. norm or n == norm .. " city"
end

-- The offered place Gemini picked. Second value: true when the pick does not
-- fit the rest of the record, so nothing in it can be relied on.
local function picked(rec, norm, ctx)
    local options = ctx.options
    local option = options[rec.pick]
    if not option then return nil end
    local row, fits = option.row, false
    for n in pairs(option.norms) do
        if has_word(n, norm) or has_word(norm, n) then fits = true end
    end
    fits = fits and fits_type(row, rec)
    if rec.lat then
        local km = distance(row, rec)
        -- The list lacks the right one: Gemini's own position stands.
        if fits and ONE_SPOT[row.kind] and km > near_limit(row) then return nil end
        fits = fits and km <= (row.kind == "river" and RIVER_LENGTH or CONTRADICTS * near_limit(row))
            and not wrong_side(row, rec)
        -- Some way off, and another place offered for the name is nearer.
        if fits and km > near_limit(row) then
            for _, other in pairs(options) do
                if other.norms[norm] and own_name(other.row, norm, ctx.fold) and fits_type(other.row, rec)
                    and distance(other.row, rec) < km then fits = false end
            end
        end
    else
        -- Without a position the country must leave only this one.
        fits = fits and rec.country ~= nil and same_country(row, rec)
        for _, other in pairs(options) do
            if other.row.id ~= row.id and other.norms[norm] and own_name(other.row, norm, ctx.fold)
                and fits_type(other.row, rec) and same_country(other.row, rec) then fits = false end
        end
    end
    if not fits then return nil, true end
    return row
end

-- The real place a fictional one is near. The text names it, so it counts for more
-- than the position, which Gemini may take from a namesake ("the Bramford" in New
-- York, put at Bramford in England): then it is the book's own place of that name,
-- or a well-known one.
local function anchor_of(rec, ctx)
    if not rec.anchor then return nil end
    local names = { rec.anchor, rec.anchor:match("^(.-)%s*,") }
    local at = { country = rec.country, lat = rec.lat, lon = rec.lon }
    for _, name in ipairs(names) do
        local row = settle(ctx.lookup(ctx.fold(name)), at)
        if row then return row end
    end
    for _, name in ipairs(names) do
        local norm = ctx.fold(name)
        local one, best = ctx.settled.only[norm], nil
        if one and one.place.id then return one.place end
        for _, row in ipairs(ctx.lookup(norm)) do
            -- "Near Boise" may well be a day's ride from it.
            local near = rec.lat and rank.strong(row) and same_country(row, rec) and distance(row, rec) <= NEAR_OTHER
            if row.is_primary == 1 and (near or rank.famous(row)) and (not best or (row.population or 0) > (best.population or 0)) then best = row end
        end
        if best then return best end
    end
end

-- A sea or ocean Gemini puts on land, far from any coast ("Atlantic Ocean" in
-- the middle of America): the position is wrong. LAND_REACH: squares of the
-- country grid, about 100 km.
local WATER = { ocean = true, sea = true, gulf = true, strait = true, straits = true, channel = true }
local OCEANS = { atlantic = true, pacific = true, arctic = true, antarctic = true }
local LAND_REACH = 3
local land
local function is_water(name, ctx)
    local n = ctx.fold(name or "")
    if OCEANS[n] then return true end
    for w in n:gmatch("%S+") do
        if WATER[w] then return true end
    end
    return false
end
local function water_on_land(ai, rec, ctx)
    if not (is_water(ai.name, ctx) or is_water(rec.name, ctx)) or not ai.lat or not ai.lon then return false end
    land = land or require("whereabouts/countrynames").new(require("whereabouts/countrydata"))
    return land:inland(ai.lat, ai.lon, LAND_REACH)
end

-- Where rec's place is: { row = database place, point = where on a river } or { ai = fields of an
-- approximate place }, or nil when the record does not settle it, with
-- "mismatch" when Gemini's pick is not what it says it means.
local function locate(rec, norm, ctx)
    if rec.fictional then
        local anchor = anchor_of(rec, ctx)
        -- In a fictional world the place waits for the book's map to give it a position.
        if not anchor and ctx.kind == "invented" then
            return { ai = { fictional = true, invented = true, anchor_name = rec.anchor, type = rec.type } }
        end
        if anchor and AREA[anchor.kind] then
            -- Beside "Texas" would be the middle of Texas. A town may go where Gemini
            -- puts it in the state; a street or a house would only be in the way there.
            if rec.type ~= "town" or anchor.fcode ~= "ADM1" or not rec.lat or distance(anchor, rec) > NEAR.region then
                return nil, "vague"
            end
            anchor = plain(anchor)
            anchor.lat, anchor.lon = rec.lat, rec.lon
        end
        return anchor and { ai = { fictional = true, anchor_row = plain(anchor), type = rec.type } } or nil
    end
    local row, contradiction = picked(rec, norm, ctx)
    if contradiction then return nil, "mismatch" end
    if not row then
        for _, name in ipairs({ rec.modern_name or rec.name, rec.name }) do
            local n = ctx.fold(name)
            local rows = ctx.lookup(n)
            -- "Atlantic Ocean" is not Atlantic County.
            if is_water(rec.modern_name, ctx) then
                local wet = {}
                for _, r in ipairs(rows) do
                    if is_water(r.name, ctx) then wet[#wet + 1] = r end
                end
                rows = wet
            end
            row = row or settle(rows, rec)
            if rec.type == "river" then
                row = row or settle(ctx.lookup(n .. " river"), rec) or settle(ctx.lookup("river " .. n), rec)
            end
        end
    end
    if row then
        -- The database has one point for a river, often its mouth.
        local point = row.kind == "river" and rec.lat and distance(row, rec) > NEAR.town
            and { lat = rec.lat, lon = rec.lon } or nil
        return { row = plain(row), point = point, full = row }
    end
    if rec.lat then
        return { ai = { name = rec.modern_name, lat = rec.lat, lon = rec.lon, country = rec.country,
            type = rec.type } }
    end
    return nil
end

-- The places already confirmed for the book, for judging the next ones:
-- points, the countries they are in, and the names.
local function settled_places(D)
    -- only[norm]: { key, place } when the name is one place, false when several.
    local out = { points = {}, countries = {}, norms = {}, seen = {}, only = {}, all = {} }
    function out.add(key, place, norm)
        out.norms[norm] = true
        out.all[norm] = out.all[norm] or {}
        out.all[norm][key] = place
        local one = out.only[norm]
        if one == nil then out.only[norm] = { key = key, place = place }
        elseif one and one.key ~= key then out.only[norm] = false end
        if out.seen[key] then return end
        out.seen[key] = true
        -- A place of a fictional world has no position to measure from.
        if place.lat then out.points[#out.points + 1] = place end
        if place.country then out.countries[place.country] = true end
    end
    for _, m in ipairs(D.mentions) do
        local p = D.places[m.key]
        if p and m.norm and bookdata.layer(m) == "ai" then out.add(m.key, p, m.norm) end
    end
    return out
end

-- With this many places confirmed, the book has a region of its own.
local ENOUGH_PLACES = 5
-- A place this near (km) to one of them belongs to it, whatever the country.
local SAME_REGION = 600

-- A little known place in a country the book has not been to: more likely a
-- wrong match. Not when the passage names the country or state.
-- Nor an island, a river or a region that Gemini names as one: it is towns that
-- share their names with people and things.
local WILD = { region = true, country = true, river = true, lake = true, mountain = true, island = true }
local function far_away(place, quote, ctx, rec, norm)
    local p = place.row or place.ai
    if place.row and WILD[rec.type] and place.row.kind ~= "town" and not ctx.common[norm] then
        -- By its own name, or one of several words: not "Sanka" for Saga in Japan.
        local own = ctx.fold(place.row.name or "")
        if norm:find(" ", 1, true) or has_word(own, norm) or ctx.fold(rec.modern_name or "") == own then return false end
    end
    local settled = ctx.settled
    if not p.lat or #settled.points < ENOUGH_PLACES or not p.country or settled.countries[p.country] then return false end
    if place.row and rank.famous(place.row) then return false end
    for _, q in ipairs(settled.points) do
        if geo.distance_km(p.lat, p.lon, q.lat, q.lon) <= SAME_REGION then return false end
    end
    local folded = ctx.fold(quote)
    for _, region in ipairs({ p.country_name or "", p.admin1 or "" }) do
        local norm = ctx.fold(region)
        if norm ~= "" and norm ~= ctx.fold(p.name or "") and has_word(folded, norm) then return false end
    end
    return true
end

-- A town given this near (km) to one of the offline map is that town.
local SAME_TOWN = 25
-- A small town that only answers to the name ("Stone House" for Barnett),
-- when Gemini did not say that is the town it means.
local function other_name(rec, row, norm, ctx)
    if not row or row.kind ~= "town" or rank.strong(row) then return false end
    local own = ctx.fold(row.name or "")
    -- Munich in a German book: "München" is its name there, and Gemini puts it there.
    if (row.population or 0) >= rank.STRONG_MIN_POPULATION and rec.modern_name and rec.lat and ctx.fold(rec.modern_name) == norm
        and geo.distance_km(rec.lat, rec.lon, row.lat, row.lon) <= SAME_TOWN then return false end
    return not has_word(own, norm) and not has_word(norm, own)
        and not (rec.modern_name and ctx.fold(rec.modern_name) == own)
end

-- "Nebraska" matched to Nebraska City, a small town: the state or country is meant.
local function area_instead(full, norm, ctx)
    if not full or full.kind ~= "town" or full.fcode == "PPLC" or rank.strong(full)
        or ctx.fold(full.name or "") ~= norm .. " city" then return nil end
    for _, row in ipairs(ctx.lookup(norm)) do
        if (row.fcode == "ADM1" or row.fcode == "PCLI") and ctx.fold(row.name or "") == norm then return row end
    end
end

-- "Canton" is the city of Guangzhou, not the province of Guangdong that goes by the
-- name too: the big town that has it, in a state called something else. nil when
-- the state is meant.
local function town_instead(area, norm, quote, ctx)
    if not area or area.fcode ~= "ADM1" or has_word(ctx.fold(area.name or ""), norm) then return nil end
    local folded, best = ctx.fold(quote or ""), nil
    for _, word in ipairs({ "province", "state", "region" }) do
        if has_word(folded, norm .. " " .. word) or has_word(folded, word .. " of " .. norm) then return nil end
    end
    for _, row in ipairs(ctx.lookup(norm)) do
        if row.kind == "town" and row.country == area.country and row.admin1 == area.admin1 and rank.strong(row)
            and (not best or (row.population or 0) > (best.population or 0)) then best = row end
    end
    return best
end

-- Whether the passage has the name only inside a longer name Gemini also
-- answered for, or that is on the map: "Dove" in "Lonesome Dove".
local function inside_longer(folded, norm, answered)
    for long in pairs(answered) do
        if long ~= norm and has_word(long, norm) and has_word(folded, long) then
            local rest = (" " .. folded .. " "):gsub(" " .. long:gsub("%p", "%%%0") .. " ", "  ")
            if not has_word(rest, norm) then return true end
        end
    end
    return false
end

-- The norm of a name as the offline scan would have it: "the Brazos" and
-- "Brazos's" are "brazos".
local function norm_of(name, fold_name)
    local norm = fold_name(fold.strip_possessive(name))
    return (norm:gsub("^the (.)", "%1"))
end

-- An answer without its passage, for a name that Gemini has placed elsewhere in
-- the book, always in the same place: that place, with a passage from the text.
local function known_place(rec, part, to, ctx)
    local norm = norm_of(rec.name, ctx.fold)
    local one = ctx.settled.only[norm]
    if not one or type(one.key) ~= "string" then return nil end
    for _, item in ipairs(to.items) do if item.norm == norm then return nil end end
    local from = 1
    while true do
        local start, stop = part.text:find(rec.name, from, true)
        if not start then return nil end
        local around = part.text:sub(math.max(1, start - 1), start - 1) .. part.text:sub(stop + 1, stop + 1)
        if not around:find("[A-Za-z0-9\128-\255]") and not people.doubt(part.text, start, stop, ctx, one.place) then
            local quote, at = ctx.passage(part.text, start, stop)
            return { norm = norm, text = rec.name, off = part.off + at, quote = quote, accepted = true,
                place = one.place.id and { row = plain(one.place) } or { key = one.key } }
        end
        from = stop + 1
    end
end

-- A name already placed in the book, and now a little
-- beside it (the town "Tay Ninh", then its province): the same place, not a second pin.
local SAME_SPOT = 100
local function same_again(place, norm, ctx)
    local p = place.row or place.ai
    local had = ctx.settled.all[norm]
    if not had or not p.lat or p.fictional or place.row and had["g" .. place.row.id] then return nil end
    local best, best_km
    for key, q in pairs(had) do
        local km = type(key) == "string" and not q.fictional and q.country and q.country == p.country
            and geo.distance_km(p.lat, p.lon, q.lat, q.lon)
        if km and km <= SAME_SPOT and (not best_km or km < best_km) then best, best_km = key, km end
    end
    if not best then return nil end
    return had[best].id and { row = plain(had[best]) } or { key = best }
end

-- "Pines" for Wayward Pines: the whole name of an invented place, when the passage
-- has it and Gemini gives it, or the book has it from before. Changes rec.
local function whole_name(rec, ctx)
    if rec.verdict ~= "accept" or not rec.fictional or not rec.quote then return end
    local norm, quote = norm_of(rec.name, ctx.fold), ctx.fold(rec.quote)
    if norm == "" then return end
    local function longer(name)
        local long = name and ctx.fold(name) or ""
        return long ~= norm and has_word(long, norm) and has_word(quote, long)
    end
    if longer(rec.modern_name) then rec.name = rec.modern_name return end
    for _, one in pairs(ctx.settled.only) do
        if one and one.place.fictional and longer(one.place.name) then rec.name = one.place.name return end
    end
end

-- The name of rec as its passage writes it: the same, or in capitals as in a
-- heading ("WILLISTON"), or less of it: Gemini gives "East Glacier Park" or
-- "Browning, Montana" where the book has "East Glacier" and "Browning". nil when
-- the passage has none of these. Never down to one word of a longer name, other
-- than before a comma: "Bangor Street" is not Bangor.
local function as_written(rec, quote, ctx)
    local folded = ctx.fold(quote)
    local function here(name)
        if not has_word(folded, norm_of(name, ctx.fold)) then return nil end
        local capitals = evidence.upper(name)
        return not quote:find(name, 1, true) and quote:find(capitals, 1, true) and capitals or name
    end
    local name = rec.name
    local found = here(name)
    if found or rec.verdict ~= "accept" or rec.fictional then return found end
    name = name:match("^(.-)%s*,") or name
    found = name ~= "" and here(name)
    while not found do
        name = name:match("^(%S+%s.*%S)%s+%S+$")
        if not name then return nil end
        found = not name:find(" %l+$") and here(name) -- not "University of"
    end
    return found
end

-- Where part first names the place, when that is before byte stop: the end of the
-- name there. A use that reads as a person does not count.
local function first_use(part, name, stop, ctx, row, type)
    for _, written in ipairs({ name, evidence.upper(name) }) do
        for _, hit in ipairs(names_in.find(part.text, { written })) do
            if hit.to >= stop then break end
            if not people.doubt(part.text, hit.from, hit.to, ctx, row, type) then stop = hit.to break end
        end
    end
    return part.off + stop
end

-- Where part first names rec's accepted place, other than as a person: the
-- passage there, and where the name starts and the passage ends. nil when nowhere.
local function named_at(rec, part, ctx)
    if rec.verdict ~= "accept" or rec.fictional then return nil end
    for _, name in ipairs({ rec.name, rec.name:match("^(.-)%s*,") }) do
        for _, hit in ipairs(name ~= "" and names_in.find(part.text, { name, evidence.upper(name) }) or {}) do
            if not people.doubt(part.text, hit.from, hit.to, ctx, nil, rec.type) then
                local quote, stop = ctx.passage(part.text, hit.from, hit.to)
                return quote, hit.from, stop
            end
        end
    end
end

-- Whether text says that name is the town at place: "Hell, Michigan", "the town of Purgatory".
local SETTLEMENT = { town = true, city = true, village = true }
local function says_town(text, name, place, ctx)
    local at = 1
    while true do
        local from, to = text:find(name, at, true)
        if not from then return false end
        local kind = text:sub(math.max(1, from - 12), from - 1):lower():match("(%a+)%s+of%s+$")
        if kind and SETTLEMENT[kind] then return true end
        local after = ctx.fold(text:sub(to + 1, to + 40)) .. " "
        for _, region in ipairs({ place.admin1 or "", place.country_name or "" }) do
            local norm = ctx.fold(region)
            if norm ~= "" and after:sub(1, #norm + 1) == norm .. " " then return true end
        end
        at = to + 1
    end
end

-- The afterlife is nowhere on Earth: no pin on a town of that name, nor beside
-- a real place, unless the book has said it means a town.
local function not_on_earth(place, rec, norm, part, ctx)
    if not otherworld[norm] or ctx.chosen(norm) or ctx.real_towns[norm] then return false end
    local ai = place and place.ai
    if ai and ai.invented then return false end -- no pin until the book's own map gives one
    if says_town(part.text, rec.name, place and place.row or ai and (ai.anchor_row or ai) or {}, ctx) then
        ctx.real_towns[norm] = true
        return false
    end
    return true
end

-- Checks one record against its part of the text. Returns an item to save,
-- or nil and the reason when the text does not support it.
local function check(rec, part, ctx)
    local norm = norm_of(rec.name, ctx.fold)
    if norm == "" or not rec.quote then return nil, "no_quote" end
    local quote, stop, start = evidence.find(part.text, rec.quote)
    local exact = quote ~= nil
    if not quote then quote, stop, start = evidence.find(part.text, rec.quote, true) end
    if not quote then return nil, "quote_not_in_text" end
    -- The passage must hold the name, and say something about it.
    local name = as_written(rec, quote, ctx)
    if not name then
        -- The passage is about the place without naming it, as under a heading
        -- that does ("WILLISTON, NORTH DAKOTA"): the passage that names it instead.
        quote, start, stop = named_at(rec, part, ctx)
        if not quote then return nil, "name_not_in_quote" end
        exact, name = true, as_written(rec, quote, ctx)
        if not name then return nil, "name_not_in_quote" end
    end
    -- With other capitals, the name must still be one: "He was reading" is not Reading.
    if not exact and not quote:find(name, 1, true) then return nil, "quote_not_in_text" end
    if name ~= rec.name then
        rec.modern_name = rec.modern_name or rec.name
        rec.name, norm = name, norm_of(name, ctx.fold)
    end
    local folded = ctx.fold(quote)
    if not folded:find("%S+ %S+ %S+") then return nil, "quote_too_short" end
    local item = { norm = norm, text = rec.name, off = part.off + stop, quote = quote }
    if rec.verdict ~= "accept" then
        if people.in_passage(part.text, rec.name, start, stop, ctx) == "person" then item.why = "person" end
        return item
    end
    local place, why = locate(rec, norm, ctx)
    local full = place and place.full
    if place then place.full = nil end
    if not_on_earth(place, rec, norm, part, ctx) then return nil, "not_on_earth" end
    -- A place of the database may well be named inside another's name.
    if not full and (inside_longer(folded, norm, ctx.answered) or inside_longer(folded, norm, ctx.settled.norms)) then return nil, "part_of_name" end
    local area = area_instead(full, norm, ctx)
    if area then place, full = { row = plain(area) }, area end
    local town = town_instead(full, norm, quote, ctx)
    if town then place, full = { row = plain(town) }, town end
    local doubt = not (place and place.ai and place.ai.fictional)
        and people.in_passage(part.text, rec.name, start, stop, ctx, place and place.row, rec.type)
    if not doubt and place and not ctx.chosen(norm) then
        local guessed = not full and place.ai and not place.ai.fictional
        if people.vessel(quote, rec.name, rec.modern_name, ctx.fold) then doubt = "vessel"
        elseif guessed and (people.titled(rec.name, ctx.fold) or people.titled(rec.modern_name or "", ctx.fold)) then
            doubt = "person"
        elseif guessed and water_on_land(place.ai, rec, ctx) then doubt = "wrong_spot"
        elseif place.ai and place.ai.fictional then
            -- "Clara's orchard": nothing more than a character's name.
            if ctx.characters[norm] then doubt = people.unsupported(part.text, rec.name, ctx, nil, rec.type, false, true) end
        elseif other_name(rec, full, norm, ctx) then doubt = "mismatch"
        elseif far_away({ row = full, ai = place.ai }, quote, ctx, rec, norm) then doubt = "far"
        else
            doubt = people.unsupported(part.text, rec.name, ctx, full, rec.type, ctx.settled.norms[norm], ctx.characters[norm])
        end
    end
    if doubt then
        item.why = doubt
        if doubt == "alone" then item.place = place end
    else
        place = place and same_again(place, norm, ctx) or place
        item.accepted, item.place, item.why = true, place, why
        item.first = first_use(part, rec.name, stop, ctx, full, rec.type)
        if place and place.key then return item end
        if place and place.row then ctx.settled.add("g" .. place.row.id, place.row, norm)
        elseif place and place.ai.lat then ctx.settled.add(place.ai, place.ai, norm) end
    end
    return item
end

-- A place Gemini gave without the passage that proves it, though it says which place
-- it is: the first passage of the text that names it takes the same checks. Not for a
-- name this book has already, or that the same reply rejects or gives for another place.
local function unquoted(rec, part, to, ctx, others)
    if rec.quote or rec.verdict ~= "accept" or not (rec.pick or rec.lat) then return nil end
    local norm = norm_of(rec.name, ctx.fold)
    if norm == "" or ctx.settled.all[norm] or to.rejected_norms[norm] then return nil end
    for _, item in ipairs(to.items) do if item.norm == norm then return nil end end
    for _, e in ipairs(others) do
        local o = e.rec
        if o ~= rec and o.ch == rec.ch and not o.quote and o.verdict == "accept" and norm_of(o.name, ctx.fold) == norm
            and (o.pick ~= rec.pick or o.lat and rec.lat and geo.distance_km(o.lat, o.lon, rec.lat, rec.lon) > NEAR.town) then return nil end
    end
    local quote = named_at(rec, part, ctx)
    if not quote then return nil end
    rec.quote = quote
    local item = check(rec, part, ctx)
    rec.quote = nil
    return item
end

-- An approximate place: the one already made for this name or under the same
-- modern name ("the Walls" and "Adobe Walls"), or a new one.
-- A new key for a place of Gemini's: never that of a place still kept.
local function new_key(D, A)
    repeat A.next_place = (A.next_place or 0) + 1 until not D.places["a" .. A.next_place]
    return "a" .. A.next_place
end

local function ai_place(D, item)
    local fields = item.place.ai
    local anchor = fields.anchor_row
    local A = ai_apply.layer(D)
    if fields.invented then
        for key, p in pairs(D.places) do
            if p.invented and p.norm == item.norm then
                p.anchor = p.anchor or fields.anchor_name
                return key
            end
        end
        local key = new_key(D, A)
        D.places[key] = { key = key, norm = item.norm, name = item.text, ai = true, fictional = true,
            invented = true, kind = "fictional", anchor = fields.anchor_name, type = fields.type }
        return key
    end
    for key, p in pairs(D.places) do
        local same = p.norm == item.norm
            or (not anchor and fields.name ~= nil and (p.name or ""):lower() == fields.name:lower())
        if p.ai and same and not p.invented and p.fictional == (anchor ~= nil) then
            if anchor and p.by_book then return key end -- the book has said where it is
            -- An ocean is one place, wherever in it the position given is.
            if not anchor and ((p.name or "") .. (fields.name or "")):lower():find("ocean", 1, true) then return key end
            -- The anchor may change from chapter to chapter; the place does not.
            if anchor and geo.distance_km(p.lat, p.lon, anchor.lat, anchor.lon) <= NEAR.region then return key end
            if not anchor and geo.distance_km(p.lat, p.lon, fields.lat, fields.lon) <= NEAR.town then return key end
        end
    end
    local key = new_key(D, A)
    local place = { key = key, norm = item.norm, ai = true, approximate = true, fictional = anchor ~= nil,
        type = fields.type }
    if anchor then
        place.name, place.kind, place.anchor = item.text, "fictional", anchor.name
        place.lat, place.lon = bookdata.beside(D, anchor)
        place.country, place.country_name, place.admin1 = anchor.country, anchor.country_name, anchor.admin1
    else
        place.name, place.kind = fields.name or item.text, "approximate"
        place.lat, place.lon, place.country = fields.lat, fields.lon, fields.country
    end
    D.places[key] = place
    return key
end

-- Puts a river's pin where the story first meets it. pos: { ch, off } of this
-- mention. again[key]: the pin's point came from the chapter being replaced.
-- A pin the reader marked (exact or approximate) stays where it is.
local function place_on_river(D, key, point, pos, again)
    local p = D.places[key]
    local at = p.river_at
    if (at and not p.approximate) or (p.approximate and not at) then return end
    if at and not again[key] and not bookdata.before(pos, at) then return end
    p.lat, p.lon, p.approximate, p.river_at, again[key] = point.lat, point.lon, true, pos, nil
end

-- Puts a finished chapter's items in place of its earlier AI results.
-- ignored: names the reader ignores in all books.
local function save_chapter(D, ch, items, summary, ignored)
    local A = ai_apply.layer(D)
    local found = {}
    for _, item in ipairs(items) do
        if item.accepted then found[item.norm] = true end
    end
    local keep = {}
    for _, m in ipairs(D.mentions) do
        -- A place the reader corrected stays, even if this time Gemini missed it.
        local corrected = bookdata.choice(D, m.norm) or (D.edits.split or {})[m.norm]
        if bookdata.layer(m) ~= "ai" or m.ch ~= ch
            or (corrected and not found[m.norm]) then keep[#keep + 1] = m end
    end
    D.mentions = keep
    local again = {}
    for key, p in pairs(D.places) do
        if p.river_at and p.river_at.ch == ch then again[key] = true end
    end
    local unresolved, listed = {}, {}
    for _, item in ipairs(items) do
        local norm = item.norm
        local choice = bookdata.choice(D, norm)
        if not bookdata.is_removed(D, norm) and (choice or not (ignored[norm] or ignored["the " .. norm])) then
            local key = choice
            if item.accepted and not key and item.place then
                if item.place.key then key = D.places[item.place.key] and item.place.key or nil
                else key = item.place.row and bookdata.add_place(D, item.place.row) or ai_place(D, item) end
                if item.place.point then place_on_river(D, key, item.place.point, { ch = ch, off = item.off }, again) end
                if key then key = bookdata.redirected(D, norm, key) end
            end
            if key == false then
                summary.removed = (summary.removed or 0) + 1
            elseif item.accepted and key then
                bookdata.add_mention(D, { key = key, text = item.text, norm = norm, ch = ch, off = item.off,
                    source = "ai", quote = item.quote, quote_off = item.quote_off, times = item.times })
                summary.places = summary.places + 1
            elseif not listed[norm] and not choice and (item.accepted or not found[norm]) then
                listed[norm] = true
                unresolved[#unresolved + 1] = { name = item.text, norm = norm, quote = item.quote, off = item.off,
                    quote_off = item.quote_off, why = item.why }
            end
        end
    end
    summary.unresolved = summary.unresolved + #unresolved
    A.unresolved[ch] = unresolved[1] and unresolved or nil
    A.done[ch], A.redo[ch], A.partial[ch] = true, nil, nil
    -- Approximate places nothing refers to any more.
    local used = {}
    for _, m in ipairs(D.mentions) do used[m.key] = true end
    for _, key in pairs(D.edits.resolved) do used[key] = true end
    for _, to in pairs(D.edits.split or {}) do
        for from, key in pairs(to) do used[from], used[key] = true, true end
    end
    for key, p in pairs(D.places) do
        if p.ai and not used[key] and not bookdata.is_marked(D, key) then D.places[key] = nil end
    end
end

-- Whether a listed name is so well known as a place that it should not vanish
-- because Gemini skipped or rejected it: a country or state, or a city of
-- 100,000 or more that the text goes to or is in. A rejected name always needs
-- such a word before it.
local function well_known(c, at, rejected, ctx)
    if ctx.common[c.norm] or ctx.given[c.norm] then return nil end
    for _, row in ipairs(c.options) do
        local area = row.fcode == "PCLI" or row.fcode == "ADM1"
        if row.is_primary == 1 and rank.strong(row) and (at.cue or (area and not rejected))
            and ctx.fold(row.name or "") == c.norm then return row end
    end
end

-- The words round bytes a..b of text on one line, and where they end.
local function passage(text, a, b)
    local from, to = math.max(1, a - 80), math.min(#text, b + 40)
    local before, after = text:sub(from, a - 1), text:sub(b + 1, to)
    if from > 1 then before = before:match("^[^ \t-\r]*[ \t-\r]+(.*)$") or "" end
    if to < #text then after = after:match("^(.*)[ \t-\r]+[^ \t-\r]*$") or "" end
    before = before:match("([^\r\n]*)$")
    after = after:match("^([^\r\n]*)")
    return ((before .. text:sub(a, b) .. after):gsub("\194\160", " "):gsub("[ \t-\r]+", " ")), b + #after
end

-- Review entries for the well-known places Gemini skipped or rejected in a
-- part of a chapter. rejected: { [norm] = true }.
local function overlooked(part, items, rejected, ctx)
    local out = {}
    for _, c in ipairs(ctx.candidates or {}) do
        local at = c.at[part.ch]
        local row = at and well_known(c, at, rejected[c.norm], ctx)
        if row and not people.doubt(part.text, at.start, at.stop, ctx, row) then
            -- Not when a longer name there has an answer ("Washington, D.C.").
            local around = ctx.fold(part.text:sub(math.max(1, at.start - 30), at.stop + 30))
            local answered = false
            for _, item in ipairs(items) do
                answered = answered or item.norm == c.norm or (has_word(item.norm, c.norm) and has_word(around, item.norm))
            end
            if not answered then
                local quote, stop = passage(part.text, at.start, at.stop)
                out[#out + 1] = { norm = c.norm, text = c.text, off = part.off + stop, quote = quote,
                    why = rejected[c.norm] and "rejected" or "skipped" }
            end
        end
    end
    return out
end

-- Listed names Gemini said nothing about in a part of a long chapter, without a
-- word such as "in" before them: no use alone, but another part may place them.
local function passed_over(part, items, answered, ctx)
    local out, have = {}, {}
    for _, item in ipairs(items) do have[item.norm] = true end
    for _, c in ipairs(ctx.candidates or {}) do
        local at = c.at and c.at[part.ch]
        -- Not "London Road": part of a longer name.
        if at and not have[c.norm] and not answered[c.norm] and not part.text:find("^ %u%l", at.stop + 1)
            and not people.doubt(part.text, at.start, at.stop, ctx, c.options and c.options[1]) then
            local quote, stop = passage(part.text, at.start, at.stop)
            out[#out + 1] = { norm = c.norm, text = c.text, off = part.off + stop, quote = quote, why = "passed" }
        end
    end
    return out
end

-- The parts of a chapter together: a place named before the passage Gemini chose is
-- known from there on, or the spoiler guard would hide it from a reader who has met it.
local function earlier_uses(items)
    local accepted, out = {}, {}
    for _, item in ipairs(items) do
        if item.accepted and item.place then
            local a = accepted[item.norm]
            local p = item.place
            local id = p.key or p.row and "g" .. tostring(p.row.id) or p.ai and p.ai.name or ""
            if not a then accepted[item.norm] = { item = item, off = item.off, id = id }
            else
                a.off = math.min(a.off, item.off)
                if a.id ~= id then a.two = true end -- one name, two places: which one is not known
            end
        end
    end
    for _, item in ipairs(items) do
        local a = accepted[item.norm]
        if a and not a.two and item.off < a.off and (item.why == "passed" or item.why == "alone" or item.why == "skipped") then
            out[#out + 1] = { norm = item.norm, text = item.text, off = item.off, quote = item.quote, accepted = true, place = a.item.place, times = 1 }
        elseif item.why ~= "passed" then
            out[#out + 1] = item
        end
    end
    return out
end

-- What became of Gemini's answers for a chapter, kept until that chapter is
-- scanned again (names and reasons, no text): answers the text did not
-- support, names it rejected, and listed names it left out. Each is one
-- string, which a Kindle saves faster than a list.
ai_apply.MAX_REPORT = 40
-- Listed names without any answer before a chapter counts as unanswered.
ai_apply.MIN_LISTED = 5
local function report(D, part, to, candidates)
    local A = ai_apply.layer(D)
    A.report = type(A.report) == "table" and A.report or {}
    local old = (part.part or 1) > 1 and A.report[part.ch] or {}
    local r = {}
    A.report[part.ch] = r
    local function keep(name, list)
        local text = table.concat(list, ", ", 1, math.min(#list, ai_apply.MAX_REPORT))
        local earlier = type(old[name]) == "string" and old[name] or ""
        r[name] = earlier .. ((earlier ~= "" and text ~= "") and ", " or "") .. text
    end
    local silent = {}
    for _, c in ipairs(candidates or {}) do
        local found = not c.chs[part.ch]
        for norm in pairs(to.answered) do found = found or has_word(norm, c.norm) or has_word(c.norm, norm) end
        if not found then silent[#silent + 1] = c.text end
    end
    keep("dropped", to.dropped)
    keep("rejected", to.rejected)
    keep("silent", silent)
end

-- Whether a reply that breaks off has answered every name listed for the one
-- chapter it is about: Gemini was then only repeating itself.
function ai_apply.covers(reply, ch, candidates, fold_text)
    local answered, listed = {}, 0
    for _, rec in ipairs(reply.records) do answered[norm_of(rec.name, fold_text)] = true end
    for _, c in ipairs(candidates or {}) do
        if c.chs[ch] then
            local found = answered[c.norm]
            for norm in pairs(found and {} or answered) do found = found or has_word(norm, c.norm) end
            if not found then return false end
            listed = listed + 1
        end
    end
    return listed > 0
end

-- Names Gemini passed over or was unsure of in one chapter, though it placed them
-- in others: "England" in chapter 9 is the England of chapters 1 to 8. They become
-- mentions of that place. Not a name with two places (unless nearly all of its mentions
-- are one of them), one that is also somebody's, or one the reader has decided about.
-- Returns how many.
local FILL = { skipped = 1, rejected = 2, mismatch = 2, alone = 1 } -- chapters that must have it
local MOSTLY = 5 -- times as many mentions as all the others together
local function bare(norm)
    return (norm:gsub("^the (.)", "%1"))
end
-- The name stands in the passage by itself: not "Latin America" or "New York Times".
local PART_OF = { latin = true, north = true, south = true, east = true, west = true, central = true,
    northern = true, southern = true, eastern = true, western = true, new = true, old = true }
local function by_itself(quote, name)
    if type(quote) ~= "string" or type(name) ~= "string" then return true end
    local from, to = quote:find(name, 1, true)
    if not from then return true end
    local before = quote:sub(1, from - 1):match("(%u%l+) $")
    return not (before and PART_OF[before:lower()]) and not quote:find("^ %u%l", to + 1)
end
-- A name Gemini placed but whose chapter has no "in" or "to" to show for it ("alone"):
-- another chapter that has one is enough, unless it reads as something else here: part of
-- a longer name ("Little Colorado", "Casa dei Priolo"), a person's, an everyday word.
local JOINS = { de = true, dei = true, del = true, della = true, di = true, da = true, von = true, van = true }
local OFTEN = 3 -- chapters that must have a place the database does not know
local function stands_alone(u, k, D)
    if type(u.quote) ~= "string" or common_words()[bare(u.norm)] then return false end
    if u.name:find("'s$") or u.name:find("\226\128\153s$") then return false end
    if not (D.places[k.key] or {}).id and k.n < OFTEN then return false end
    local from, to = u.quote:find(u.name, 1, true)
    if not from then return false end
    local before, after = u.quote:sub(1, from - 1):match("([%w\128-\255]+)[ \t]$"), u.quote:sub(to + 1)
    if after:find("^['’]s") or after:find("^\226\128\153s") then return false end
    return not before or not (JOINS[before] or before:find("^%u%l"))
end
function ai_apply.fill_in(D)
    local A = D.ai
    if type(A) ~= "table" or type(A.unresolved) ~= "table" or not next(A.unresolved) then return 0 end
    local known, characters = {}, A.characters or {}
    for _, m in ipairs(D.mentions) do
        local p = D.places[m.key]
        if p and m.norm and bookdata.layer(m) == "ai" and not m.known and not (A.not_places or {})[m.key .. "|" .. m.norm] then
            local norm = bare(m.norm)
            local k = known[norm]
            if not k then
                k = { places = {}, total = 0 }
                known[norm] = k
            end
            local at = k.places[m.key] or { chs = {}, n = 0, times = 0 }
            k.places[m.key] = at
            at.times, k.total = at.times + 1, k.total + 1
            if p.fictional and not p.invented then k.fictional = true end
            if p.invented then k.invented = true end
            if not at.chs[m.ch] then at.chs[m.ch], at.n = true, at.n + 1 end
        end
    end
    for _, k in pairs(known) do
        for key, at in pairs(k.places) do
            if not k.fictional and at.times >= MOSTLY * (k.total - at.times) then k.key, k.n = key, at.n end
        end
    end
    local filled = 0
    for ch, list in pairs(A.unresolved) do
        local left = {}
        for _, u in ipairs(list) do
            local k = u.norm and known[bare(u.norm)]
            local signs = characters[bare(u.norm)] or 0
            -- Without a reason: from before the scan knew that the book has a world of its own.
            local need = u.why and FILL[u.why] or not u.why and k and k.invented and 1
            if k and k.key and by_itself(u.quote, u.name) and need and k.n >= need and signs < bookdata.MIN_SIGNS and signs * MOSTLY <= k.total
                and not bookdata.is_removed(D, u.norm) and not bookdata.choice(D, u.norm)
                and not (D.edits.split or {})[u.norm] and (u.why ~= "alone" or stands_alone(u, k, D)) then
                bookdata.add_mention(D, { key = k.key, text = u.name, norm = u.norm, ch = ch, off = u.off,
                    source = "ai", quote = u.quote, quote_off = u.quote_off, times = 1 })
                filled = filled + 1
            else
                left[#left + 1] = u
            end
        end
        A.unresolved[ch] = left[1] and left or nil
    end
    return filled
end

-- "Leeds and London": a big city named together with a place of the same country
-- is a place too, though no "in" or "to" shows it. Returns how many were added.
local function together(quote, name, other)
    for _, word in ipairs({ " and ", " or " }) do
        for i, pair in ipairs({ name .. word .. other, other .. word .. name }) do
            local from, to = quote:find(pair, 1, true)
            -- Not "Mary Leeds and London", nor "London and Leeds Road".
            if from and not quote:sub(1, from - 1):find("%u[%w\128-\255]*[ \t]$") and not quote:find("^[ \t]+%u", to + 1)
                and not quote:find("^[%w\128-\255]", to + 1) and (i == 1 or not quote:find("^['\226]", to + 1)) then return true end
        end
    end
    return false
end
local function join_in(D, ctx)
    local A, added = D.ai, 0
    if type(A) ~= "table" or type(A.unresolved) ~= "table" then return 0 end
    for ch, list in pairs(A.unresolved) do
        local left = {}
        for _, u in ipairs(list) do
            local row
            if u.why == "alone" and type(u.quote) == "string" and u.norm and not common_words()[u.norm] and not (ctx.given or {})[u.norm]
                and ((A.characters or {})[u.norm] or 0) == 0 and not bookdata.is_removed(D, u.norm) and not bookdata.choice(D, u.norm)
                and not (D.edits.split or {})[u.norm] then
                for _, r in ipairs(ctx.lookup(u.norm)) do
                    if not row and r.is_primary == 1 and rank.strong(r) and ctx.fold(r.name or "") == u.norm then row = r end
                end
            end
            local found = false
            for _, m in ipairs(row and D.mentions or {}) do
                local p = D.places[m.key]
                if m.ch == ch and p and p.id and p.country == row.country and m.text and m.norm ~= u.norm and bookdata.layer(m) == "ai"
                    and not (A.not_places or {})[m.key .. "|" .. (m.norm or "")] and together(u.quote, u.name, m.text) then
                    found = true
                    break
                end
            end
            if found then
                bookdata.add_mention(D, { key = bookdata.add_place(D, plain(row)), text = u.name, norm = u.norm, ch = ch, off = u.off,
                    source = "ai", quote = u.quote, quote_off = u.quote_off, times = 1 })
                added = added + 1
            else
                left[#left + 1] = u
            end
        end
        A.unresolved[ch] = left[1] and left or nil
    end
    return added
end

-- The county a book itself puts an invented place in, as in "Casterbridge, Dorset", when
-- it names just one: a database row. Not a whole country or state (nowhere in
-- particular), nor one of a list ("Casterbridge, Dorset and Kent").
local COUNTY = 100 -- km from the middle of a county that may still be in it
local function county_of(D, p, ctx)
    local names, seen, county = {}, {}, nil
    for _, m in ipairs(D.mentions) do
        if m.key == p.key and m.text and not seen[m.text] then seen[m.text], names[#names + 1] = true, m.text end
    end
    for _, m in ipairs(names[1] and D.mentions or {}) do
        for _, name in ipairs(type(m.quote) == "string" and names or {}) do
            local _, to = m.quote:find(name .. ", ", 1, true)
            local rest = to and m.quote:sub(to + 1) or ""
            local words = rest:match("^%u[%w'-]*") and rest:match("^%u[%w'-]* %u[%w'-]*") or nil
            for _, area in ipairs({ words or false, rest:match("^%u[%w'-]*") or false }) do
                local after = area and rest:sub(#area + 1)
                local found
                if area and not after:find("^ and %u") and not after:find("^ or %u") and not after:find("^, %u") then
                    for _, row in ipairs(ctx.lookup(ctx.fold(area))) do
                        if not found and row.kind == "region" and row.fcode ~= "ADM1" and row.fcode ~= "PCLI" and row.lat
                            and row.country == p.country and ctx.fold(row.name or "") == ctx.fold(area) then found = row end
                    end
                end
                if found then
                    if county and county.id ~= found.id then return nil end
                    county = found
                    break
                end
            end
        end
    end
    return county
end

local function by_gemini(D, p)
    return p.ai and p.fictional and not p.invented and p.lat and not bookdata.is_marked(D, p.key)
end

-- Moves the invented places that Gemini put outside the county the book names. What the
-- final check said was about the old pin. Returns how many moved.
local function to_county(D, ctx)
    local refused, n = (D.ai or {}).not_places or {}, 0
    for key, p in pairs(D.places) do
        local row = by_gemini(D, p) and not p.by_book and county_of(D, p, ctx)
        if row and geo.distance_km(p.lat, p.lon, row.lat, row.lon) > COUNTY then
            p.lat, p.lon = bookdata.beside(D, row)
            p.anchor, p.country_name, p.admin1, p.by_book = row.name, row.country_name, row.admin1, true
            for _, m in ipairs(D.mentions) do
                if m.key == key and m.norm then refused[key .. "|" .. m.norm] = nil end
            end
            n = n + 1
        end
    end
    return n
end

-- After the final check: an invented place pinned where the book itself puts it is not
-- taken off for a wrong pin. wrong, refused: { [id] = true }, see ai_check.parse.
function ai_apply.keep_where_the_book_says(D, wrong, refused, ctx)
    for id in pairs(wrong) do
        local p = D.places[id:match("^(.-)|") or ""]
        local row = p and by_gemini(D, p) and county_of(D, p, ctx)
        if row and geo.distance_km(p.lat, p.lon, row.lat, row.lon) <= COUNTY then refused[id] = nil end
    end
end

-- Puts right what earlier versions saved: see fill_in, join_in, to_county and town_instead. ctx: lookup,
-- fold. Returns whether anything changed.
function ai_apply.repair(D, ctx)
    if type(D.ai) ~= "table" then return false end
    local changed = join_in(D, ctx) + ai_apply.fill_in(D) + to_county(D, ctx) > 0
    local touched = {}
    for _, key in pairs(D.edits.resolved) do touched[key] = true end
    for _, to in pairs(D.edits.split or {}) do
        for from, key in pairs(to) do touched[from], touched[key] = true, true end
    end
    local moved = {}
    for _, m in ipairs(D.mentions) do
        local p = D.places[m.key]
        if p and p.id and p.kind == "region" and m.norm and bookdata.layer(m) == "ai" and not touched[m.key]
            and not bookdata.is_marked(D, m.key) and not has_word(ctx.fold(p.name or ""), m.norm) then
            local area
            for _, row in ipairs(ctx.lookup(m.norm)) do if row.id == p.id then area = row end end
            local town = town_instead(area, m.norm, m.quote, ctx)
            if town then
                moved[m.key] = true
                m.key = bookdata.add_place(D, plain(town))
                D.places[m.key].spots = D.places[m.key].spots or p.spots
                changed = true
            end
        end
    end
    for _, m in ipairs(D.mentions) do moved[m.key] = nil end
    for key in pairs(moved) do D.places[key] = nil end
    return changed
end

-- Checks a parsed reply and saves it. ctx: parts, the texts sent ({ ch, text,
-- off = bytes of the chapter before it, part, parts }); options, from
-- ai_prompt.candidates; lookup(norm), database rows; fold(text); n_chapters; ignored,
-- { [norm] = true } for the names the reader ignores in all books; candidates,
-- the list from ai_prompt.candidates (optional); given, known first names, and
-- common, everyday words (both { [norm] = true }, optional);
-- step, called between records so a long check can give the screen back (it
-- may raise to stop: nothing has been saved by then).
-- A long chapter is saved only when its last part is in; until then its
-- checked records wait in D.ai.partial.
-- A chapter with several listed names and not one answer is not saved: it
-- stays to be scanned, with what it had before.
-- A part with passed set was refused by Gemini: the chapter is done without it, and
-- D.ai.passed keeps where it was until the chapter is saved again (see known_names).
-- Returns { places, unresolved, unsupported, unanswered (chapters) }, or nil and "chapters_changed"
-- (the results belong to another chapter list) or "out_of_order".
function ai_apply.receive(D, reply, ctx)
    ctx.given, ctx.common = ctx.given or {}, ctx.common or common_words()
    local A = ai_apply.layer(D)
    if A.chapters and A.chapters ~= ctx.n_chapters then return nil, "chapters_changed" end
    local by_ch = {}
    for _, part in ipairs(ctx.parts) do
        local waiting = A.partial[part.ch]
        if (part.part or 1) > 1 and not (waiting and waiting.parts == part.parts
            and waiting.parts_done == part.part - 1) then
            return nil, "out_of_order"
        end
        by_ch[part.ch] = { part = part, items = {}, answered = {}, dropped = {}, rejected = {}, rejected_norms = {}, counted = {}, all = {} }
    end
    -- The kind of world most replies give; the reader's own choice always stays.
    ctx.kind = bookdata.kind_after_vote(D, reply.book and reply.book.world)
    local summary = { places = 0, unresolved = 0, unsupported = reply.dropped or 0, unanswered = 0 }
    ctx.settled, ctx.passage = settled_places(D), passage
    local no_quote = {}
    ctx.chosen = function(norm) return bookdata.choice(D, norm) end
    -- Names of the afterlife that a passage saved earlier shows to be a town.
    ctx.real_towns = {}
    for _, m in ipairs(D.mentions) do
        local p = m.norm and otherworld[m.norm] and m.quote and D.places[m.key]
        if p and says_town(m.quote, m.text, p, ctx) then ctx.real_towns[m.norm] = true end
    end
    -- Names that speak and act in the book, from this and earlier chapters.
    ctx.characters = {}
    local signs = {}
    for norm, n in pairs(A.characters or {}) do signs[norm] = n end
    for _, rec in ipairs(reply.records) do
        whole_name(rec, ctx)
        local to, norm = by_ch[rec.ch], norm_of(rec.name, ctx.fold)
        -- A chapter scanned again was counted the first time.
        local again = (A.done[rec.ch] or A.redo[rec.ch]) and signs[norm] ~= nil
        if to and not again and not to.counted[norm] and (signs[norm] or 0) < bookdata.MIN_SIGNS then
            if ctx.step then ctx.step() end
            to.counted[norm] = true
            local n = people.signs(to.part.text, fold.strip_possessive(rec.name), ctx)
            if n > 0 then signs[norm] = (signs[norm] or 0) + n end
        end
    end
    for norm, n in pairs(signs) do ctx.characters[norm] = n >= bookdata.MIN_SIGNS or nil end
    -- All rejections first: they tell on shorter names ("Aus Frank" on "Aus").
    for _, rec in ipairs(reply.records) do
        local to = by_ch[rec.ch]
        if to and rec.verdict == "reject" then to.rejected_norms[norm_of(rec.name, ctx.fold)] = true end
        if to then to.all[norm_of(rec.name, ctx.fold)] = true end
    end
    for _, rec in ipairs(reply.records) do
        if ctx.step then ctx.step() end
        local to = by_ch[rec.ch]
        if to then to.answered[norm_of(rec.name, ctx.fold)] = true end
        if to and rec.verdict == "reject" then
            if not to.rejected[rec.name] then to.rejected[#to.rejected + 1] = rec.name end
            to.rejected[rec.name] = true
        elseif to then
            ctx.rejected, ctx.answered = to.rejected_norms, to.all
            local item, why = check(rec, to.part, ctx)
            if item then
                to.items[#to.items + 1] = item
            elseif why == "no_quote" or why == "quote_not_in_text" then
                no_quote[#no_quote + 1] = { rec = rec, why = why }
            else
                summary.unsupported = summary.unsupported + 1
                to.dropped[#to.dropped + 1] = rec.name .. " (" .. why .. ")"
            end
        end
    end
    -- Last, so that the rest of the reply can vouch for them.
    for _, e in ipairs(no_quote) do
        if ctx.step then ctx.step() end
        local rec = e.rec
        local to = by_ch[rec.ch]
        local norm = norm_of(rec.name, ctx.fold)
        local item = (not otherworld[norm] or ctx.real_towns[norm]) and known_place(rec, to.part, to, ctx)
            or unquoted(rec, to.part, to, ctx, no_quote)
        if item then
            to.items[#to.items + 1] = item
        else
            summary.unsupported = summary.unsupported + 1
            to.dropped[#to.dropped + 1] = rec.name .. " (" .. e.why .. ")"
        end
    end
    for _, to in pairs(by_ch) do
        if ctx.step then ctx.step() end
        for _, item in ipairs(overlooked(to.part, to.items, to.rejected_norms, ctx)) do to.items[#to.items + 1] = item end
        if (to.part.parts or 1) > 1 then
            for _, item in ipairs(passed_over(to.part, to.items, to.answered, ctx)) do to.items[#to.items + 1] = item end
        end
    end
    -- A town with nothing to show for it in one chapter, but plainly a place in another.
    for _, to in pairs(by_ch) do
        for _, item in ipairs(to.items) do
            if item.why == "alone" then
                if ctx.settled.norms[item.norm] then item.accepted, item.why = true, nil else item.place = nil end
            end
        end
    end
    -- Gemini quotes a name once or twice a chapter. How often the text really
    -- has it goes with the first of its passages.
    for _, to in pairs(by_ch) do
        if ctx.step then ctx.step() end
        -- A place is known from where the text first names it, not only from the
        -- passage Gemini chose. A name with two passages may be two places.
        local passages = {}
        for _, item in ipairs(to.items) do passages[item.norm] = (passages[item.norm] or 0) + 1 end
        for _, item in ipairs(to.items) do
            if item.accepted and item.first and item.first < item.off and passages[item.norm] == 1 then
                item.off, item.quote_off = item.first, item.off
            end
            item.first = nil
        end
        local first, names = {}, {}
        for _, item in ipairs(to.items) do
            local name = item.accepted and names_in.one_spaced(item.text)
            if name and #name > 1 and not first[name] then
                first[name], names[#names + 1] = item, name
                item.times = 0
            elseif name and first[name] then
                first[name].more = (first[name].more or 0) + 1 -- counted as one each below
            end
        end
        for _, hit in ipairs(names_in.find(names_in.one_spaced(to.part.text), names)) do
            first[hit.name].times = first[hit.name].times + 1
        end
        for _, item in pairs(first) do
            item.times, item.more = math.max(1, item.times - (item.more or 0)), nil
        end
    end
    -- Everything is checked: from here on nothing yields or fails half way.
    A.chapters = ctx.n_chapters
    A.characters = signs
    for _, name in ipairs({ "setting", "period" }) do
        A.context[name] = reply.book[name] or A.context[name]
    end
    if reply.book.world then bookdata.vote_kind(D, reply.book.world) end
    if reply.book.genre then bookdata.vote_genre(D, reply.book.genre) end
    local function unanswered(part)
        if next(by_ch[part.ch].answered) then return false end
        local listed = 0
        for _, c in ipairs(ctx.candidates or {}) do
            if c.chs[part.ch] then listed = listed + 1 end
        end
        return listed >= ai_apply.MIN_LISTED
    end
    A.passed = A.passed or {}
    for _, part in ipairs(ctx.parts) do
        local items = by_ch[part.ch].items
        local passed = (part.part or 1) > 1 and A.partial[part.ch].passed or nil
        if part.passed then
            passed = passed or {}
            passed[#passed + 1] = { from = part.off + 1, to = part.off + #part.text }
        end
        -- A long chapter waits for its last part; one part without answers is enough.
        local skip = not part.passed and unanswered(part) or ((part.part or 1) > 1 and A.partial[part.ch].unanswered) or false
        report(D, part, by_ch[part.ch], ctx.candidates)
        if (part.part or 1) > 1 then
            local all = {}
            for _, list in ipairs({ A.partial[part.ch].items, items }) do
                for _, item in ipairs(list) do all[#all + 1] = item end
            end
            items = all
        end
        if (part.part or 1) > 1 and part.part == part.parts then items = earlier_uses(items) end
        if (part.part or 1) < (part.parts or 1) then
            A.partial[part.ch] = { parts = part.parts, parts_done = part.part or 1, items = items, unanswered = skip or nil, passed = passed }
        elseif skip then
            summary.unanswered = summary.unanswered + 1
            A.partial[part.ch] = nil
        else
            save_chapter(D, part.ch, items, summary, ctx.ignored or {})
            A.passed[part.ch] = passed
        end
    end
    local filled = join_in(D, ctx) + ai_apply.fill_in(D)
    to_county(D, ctx)
    summary.places, summary.unresolved = summary.places + filled, math.max(0, summary.unresolved - filled)
    return summary
end

-- Finds in what Gemini refused to read of chapter ch the names that other text
-- established as a place, and adds each where it first is there. Nobody has judged how
-- this text uses them, so a name is left alone that is an everyday word, a first name, a
-- character's or part of a longer name, or that Gemini took for something else elsewhere
-- in the chapter. mentions: the established ones. ctx: given, lookup and fold, as for
-- receive. Returns how many.
local ONE_AREA = 350 -- km: "England" pinned as England and as the United Kingdom
function ai_apply.known_names(D, ch, text, mentions, ctx)
    local A, common = ai_apply.layer(D), common_words()
    ctx = { given = ctx.given or {}, common = common, lookup = ctx.lookup, fold = ctx.fold }
    local keep, not_here = {}, {}
    for _, m in ipairs(D.mentions) do
        if not (m.known and m.ch == ch) then keep[#keep + 1] = m end
    end
    D.mentions = keep
    local said = type(A.report) == "table" and (A.report[ch] or {}).rejected
    for name in (type(said) == "string" and said or ""):gmatch("[^,]+") do not_here[norm_of(name, ctx.fold)] = true end
    for _, u in ipairs((A.unresolved or {})[ch] or {}) do
        if u.norm and not (u.why == "skipped" or u.why == "alone" or u.why == "passed") then not_here[u.norm] = true end
    end
    -- Every name is looked for, so that a longer one keeps a shorter one out of it.
    local by_name, by_norm, list = {}, {}, {}
    for _, m in ipairs(mentions) do
        local norm, name = m.norm, m.text or ""
        if norm and not m.known and D.places[m.key] then
            local keys = by_norm[norm] or { n = 0, of = {} }
            by_norm[norm], keys.n, keys.of[m.key] = keys, keys.n + 1, (keys.of[m.key] or 0) + 1
            if #name > 2 and not by_name[name] then by_name[name], list[#list + 1] = norm, name end
        end
    end
    -- One name, two places: the one it is at least three times in four or, when they are
    -- as good as the same, the usual one.
    local function usual(norm)
        local keys, top = by_norm[norm], nil
        if keys.usual ~= nil then return keys.usual end
        for key, c in pairs(keys.of) do
            if not top or c > keys.of[top] or c == keys.of[top] and key < top then top = key end
        end
        local p, near = D.places[top], true
        for key in pairs(keys.of) do
            local q = D.places[key]
            near = near and (key == top or p.lat ~= nil and q.lat ~= nil and geo.distance_km(p.lat, p.lon, q.lat, q.lon) <= ONE_AREA)
        end
        keys.usual = (near or keys.of[top] >= 0.75 * keys.n) and top or false
        return keys.usual
    end
    local function a_place(norm, from, to)
        if common[norm] or ctx.given[norm] or not_here[norm] or ((A.characters or {})[norm] or 0) >= bookdata.MIN_SIGNS then return false end
        local key = usual(norm)
        return key and by_itself(text:sub(math.max(1, from - 12), to + 3), text:sub(from, to))
            and not people.doubt(text, from, to, ctx, D.places[key]) and key
    end
    local n = 0
    for _, r in ipairs((A.passed or {})[ch] or {}) do
        local found = {}
        for _, hit in ipairs(names_in.find(text:sub(r.from, r.to), list)) do
            local norm, from, to = by_name[hit.name], r.from - 1 + hit.from, r.from - 1 + hit.to
            local key = a_place(norm, from, to)
            if key and found[norm] then found[norm].times = found[norm].times + 1
            elseif key then
                local quote, stop = passage(text, from, to)
                found[norm] = { key = key, text = hit.name, norm = norm, ch = ch, off = to, source = "ai",
                    quote = quote, quote_off = stop, times = 1, known = true }
            end
        end
        for _, m in pairs(found) do
            bookdata.add_mention(D, m)
            n = n + 1
        end
    end
    return n
end

-- What is established so far, for the next prompt: setting, period
-- and the confirmed places, most mentioned first.
-- Offline guesses and unconfirmed lookups are not part of it.
function ai_apply.context(D)
    local A = D.ai or {}
    local places = {}
    local function count(map, id, value)
        map[id] = map[id] or { id = id, value = value, n = 0 }
        map[id].n = map[id].n + 1
    end
    for _, m in ipairs(D.mentions) do
        local chosen = m.norm and bookdata.choice(D, m.norm) == m.key
        local p = D.places[m.key]
        if p and (bookdata.layer(m) == "ai" or chosen) then
            count(places, m.key, { name = p.name, label = m.text, lat = p.lat, lon = p.lon,
                country = p.country, fictional = p.fictional, anchor = p.anchor })
        end
    end
    local function ordered(map)
        local list, out = {}, {}
        for _, e in pairs(map) do list[#list + 1] = e end
        table.sort(list, function(a, b)
            if a.n ~= b.n then return a.n > b.n end
            return a.id < b.id
        end)
        for i, e in ipairs(list) do out[i] = e.value end
        return out
    end
    return { setting = A.context and A.context.setting, period = A.context and A.context.period,
        placed = ordered(places) }
end

return ai_apply
