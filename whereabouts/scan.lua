-- Shared place scanning: find (the matching, safe to run in a subprocess) and
-- apply (parent side: turns results into places and mentions in the book data).
-- Pure Lua 5.1; requires only other core modules.
local bookdata = require("whereabouts/bookdata")
local otherworld = require("whereabouts/otherworld")
local rank = require("whereabouts/rank")

local scan = {}

local ROW_FIELDS = { "id", "name", "lat", "lon", "country", "country_name",
    "admin1", "kind", "fcode", "population", "is_primary" }

local function plain_row(r)
    local c = {}
    for _, f in ipairs(ROW_FIELDS) do c[f] = r[f] end
    return c
end

-- "Cabanatuan" for Cabanatuan City, "Palawan" for Palawan Island: the
-- pack's name is the word with a plain ending or opening.
local function plain_ending(name, norm)
    local n = (name or ""):lower():gsub("[^%w]+", " "):gsub("^ +", ""):gsub(" +$", "")
    return n == norm .. " city" or n == norm .. " island" or n == "city of " .. norm
end

-- results: { { norm, text, start, rows, cue, the, in_name, loose }, ... } in
-- text order (flags as matcher:find; loose: the rows came from a variant,
-- "Brazos" as "Brazos River"). `rows` are plain copies. places_for(norm)
-- returns rows and whether they are such variants; it is called once per
-- distinct norm. features_for(norm), if given, returns natural features for a
-- single word ("pecos": Pecos River); after "the" they replace rows that have
-- none ("the Pecos" is the river, not the town). step, if given, is called
-- often along the way (see matcher:find). Also returns matcher:find's info
-- (people, lowercase words, name pairs).
function scan.find(matcher, places_for, text, step, features_for)
    local cache, loose_of, results = {}, {}, {}
    local matches, info = matcher:find(text, step)
    local FEAT = { river = true, mountain = true, lake = true, island = true, region = true, pass = true }
    for _, m in ipairs(matches) do
        local key = m.norm
        local single = m.single
        if single == nil then single = not m.norm:find(" ", 1, true) end
        local wants_feature = m.the and features_for and single
        if wants_feature then key = m.norm .. "\0the" end
        local rows = cache[key]
        if not rows then
            if step then step() end
            rows = {}
            local found, loose = places_for(m.norm)
            if wants_feature then
                local f = features_for(m.norm)
                if #found == 0 then
                    if #f > 0 then found, loose = f, true end
                elseif #f > 0 then
                    local all, seen = {}, {}
                    for _, r in ipairs(found) do all[#all + 1] = r; seen[r.id] = true end
                    for _, r in ipairs(f) do if not seen[r.id] then all[#all + 1] = r end end
                    found = all
                end
            end
            -- Only when no place has the word as its own name ("Galveston"
            -- is the town, not Galveston Island).
            local any_own = false
            for _, r in ipairs(found) do if r.is_primary == 1 then any_own = true end end
            for i, r in ipairs(found) do
                rows[i] = plain_row(r)
                if not any_own and plain_ending(r.name, m.norm) then rows[i].is_primary = 1 end
            end
            cache[key], loose_of[key] = rows, loose == true
        end
        local own = {}
        for i, r in ipairs(rows) do own[i] = plain_row(r) end
        results[#results + 1] = { norm = m.norm, text = m.text, start = m.start, rows = own,
            cue = m.cue == true, the = m.the == true, in_name = m.in_name == true, loose = loose_of[key],
            single = single }
    end
    return results, info or { people = {}, lower = {} }
end

-- Names the text has in short: "Glacier" was found (a town of its own), but the
-- text says "East Glacier", which is how East Glacier Park begins. For each result
-- of scan.find with capitalised words beside it, the longest such name, as another
-- result. starts_with(norm): the places whose name goes on after norm.
function scan.longer(results, text, starts_with, fold, step)
    local out, cache = {}, {}
    local WORD = "[A-Z\195-\223][%w'\128-\255]*" -- not the quotation marks (226)
    for _, r in ipairs(results) do
        local from, to = r.start, r.start + #r.text - 1
        local starts, stops = { from }, { to }
        for i = 1, 2 do
            local at = text:sub(math.max(1, starts[i] - 40), starts[i] - 1):match("%f[%w\128-\255]()" .. WORD .. " $")
            if not at then break end
            starts[i + 1] = math.max(1, starts[i] - 40) + at - 1
        end
        for i = 1, 2 do
            local stop = text:match("^ " .. WORD .. "()", stops[i] + 1)
            if not stop then break end
            stops[i + 1] = stop - 1
        end
        local found
        for words = #starts + #stops - 2, 1, -1 do
            for before = math.min(words, #starts - 1), math.max(0, words - #stops + 1), -1 do
                local a, b = starts[before + 1], stops[words - before + 1]
                local written = text:sub(a, b)
                local norm = fold(written)
                if not found and not norm:find("^the ") then
                    if not cache[norm] then
                        if step then step() end
                        cache[norm] = starts_with(norm)
                    end
                    if cache[norm][1] then
                        local rows = {}
                        for i, row in ipairs(cache[norm]) do rows[i] = plain_row(row) end
                        found = { norm = norm, text = written, start = a, rows = rows, cue = r.cue }
                    end
                end
            end
        end
        out[#out + 1] = found
    end
    return out
end

local function holds(list, m)
    for i = #list, 1, -1 do
        if list[i] == m then return true end
    end
    return false
end

local function allows(rows, key)
    for _, r in ipairs(rows) do
        if "g" .. r.id == key then return true end
    end
    return false
end

-- Natural features, preferred after "the" ("the Rio Grande").
local function single_word(res)
    if res.single ~= nil then return res.single end
    return not res.norm:find(" ", 1, true)
end

-- A longer name that starts with a title is a person ("General MacArthur")
-- unless a place word comes first ("to General Santos").
local TITLES = { general = true, captain = true, colonel = true, major = true, lieutenant = true,
    sergeant = true, corporal = true, private = true, admiral = true, commander = true,
    president = true, governor = true, senator = true, judge = true, doctor = true, dr = true,
    father = true, mother = true, sister = true, brother = true, uncle = true, aunt = true,
    mister = true, mr = true, mrs = true, miss = true, king = true, queen = true, prince = true,
    princess = true, lord = true, lady = true, sir = true, emperor = true, pope = true }

-- Longer names that are almost never places, though a town has the name.
local PHRASES = { ["red cross"] = true, ["rising sun"] = true, ["silver star"] = true,
    ["purple heart"] = true, ["bronze star"] = true, ["uncle sam"] = true, ["white house"] = true,
    ["holy ghost"] = true, ["holy spirit"] = true, ["good friday"] = true, ["new year"] = true,
    ["christmas eve"] = true, ["easter sunday"] = true, ["big dipper"] = true, ["milky way"] = true }

-- Endings a book may leave off a name once it is known: "Dodge" (City).
local SHORT_ENDINGS = { city = true, river = true, creek = true, springs = true, fork = true }

-- What "the" + name usually is: "the Pecos", "the Bighorns", "the Erie".
local THE_FEATURES = { river = true, mountain = true, lake = true }

local FEATURES = { river = true, mountain = true, lake = true, island = true, region = true, pass = true }

-- Evidence weight (see region) needed before far places are ruled out, and
-- the share of it that makes a country one of the book's own.
scan.REGION_MIN = 10
-- While the book's region is still unknown, each mention of a country or
-- state counts, up to this many per name.
scan.COLD_START_MENTIONS = 4
scan.REGION_SHARE = 0.05
-- Evidence of a person needed before a word stops counting as a place.
scan.PERSON_MIN = 2

local COMMON
local function default_common()
    if not COMMON then
        COMMON = {}
        for _, w in ipairs(require("whereabouts/common_words")) do COMMON[w] = true end
    end
    return COMMON
end

local function is_single(norm) return not norm:find(" ", 1, true) end

-- How much a place says about where the book is set.
local function weight(r)
    if r.fcode == "PCLI" or r.fcode == "ADM1" then return 3 end
    if rank.strong(r) then return 2 end
    return 1
end

-- The book's own countries: those with REGION_SHARE of the evidence from
-- places already found (D.scan.region); while that is too little to go on,
-- the countries and states named in this batch count too ("Texas"). nil while
-- there is still too little. Also returns the evidence by country and its total.
function scan.main_countries(D, results)
    local w, seen, total = {}, {}, 0
    for c, n in pairs(D.scan.region or {}) do
        w[c] = n
        total = total + n
    end
    for _, res in ipairs(total < scan.REGION_MIN and results or {}) do
        seen[res.norm] = (seen[res.norm] or 0) + 1
        if seen[res.norm] <= scan.COLD_START_MENTIONS then
            local best
            for _, r in ipairs(res.rows) do
                if rank.named(r) and (r.fcode == "PCLI" or r.fcode == "ADM1")
                    and (not best or (r.population or 0) > (best.population or 0)) then
                    best = r
                end
            end
            if best and best.country then w[best.country] = (w[best.country] or 0) + weight(best) end
        end
    end
    total = 0
    for _, n in pairs(w) do total = total + n end
    if total < scan.REGION_MIN then return nil end
    local main = {}
    for c, n in pairs(w) do
        if n / total >= scan.REGION_SHARE then main[c] = true end
    end
    return main, w, total
end

-- The rows of one result that may be pinned automatically (may be empty),
-- and the ones to choose from when picking afresh (a subset: natural
-- features after "the"; a pick already made stands while it is allowed).
-- o: { strictness, given, common, lower, people(norm) -> n, main }.
local function allowed(res, o)
    local level, main = o.strictness, o.main
    -- Places in no one country ("Indochina", "the Middle East") are never far.
    local function in_region(r)
        return not main or not r.country or r.country == "" or main[r.country] or rank.famous(r)
    end
    local out = {}
    local single = res.single
    if single == nil then single = is_single(res.norm) end
    if single then
        local norm = res.norm
        local person = o.people(norm) >= scan.PERSON_MIN
        local common = o.common[norm] or o.lower[norm]
        -- A known first name is never a place on its own ("Charlotte"), nor is
        -- the afterlife ("in Hell").
        for _, r in ipairs((o.given[norm] or otherworld[norm]) and {} or res.rows) do
            -- Another name of a very big city counts only if it is a real
            -- word of five letters or more ("Saigon", not "Can" or "Mex").
            local named = (rank.named(r) and (r.is_primary == 1 or r.fcode == "PCLI"
                or (#norm >= 5 and not common)))
            if named and in_region(r) then
                local strong, feature = rank.strong(r), FEATURES[r.kind] == true
                local ok
                if person then
                    ok = not res.loose and strong and res.cue
                elseif res.loose then
                    -- "Brazos" as Brazos River: only "the Brazos". An everyday
                    -- word ("the Powder", "the Third") only once the full
                    -- name is on the map.
                    ok = res.the and feature and level ~= "strict"
                        and (not common or o.on_map("g" .. r.id))
                elseif res.in_name then
                    ok = strong                       -- "Texas Rangers", not "Pea Eye"
                elseif common then
                    ok = res.cue and (strong or level ~= "strict")
                elseif level == "strict" then
                    ok = strong
                elseif level == "loose" then
                    ok = true
                else
                    ok = strong or res.cue or (res.the and feature)
                end
                if ok then out[#out + 1] = r end
            end
        end
    else
        -- A longer name is specific enough for a big region anywhere ("New
        -- England"), though not for a far town (Rio Grande, Brazil). Some
        -- phrases are never places ("Red Cross", "Uncle Sam").
        local title = TITLES[res.norm:match("^(%S+)")] and not res.cue
        for _, r in ipairs((PHRASES[res.norm] or title) and {} or res.rows) do
            if in_region(r) or (r.kind == "region" and rank.strong(r)) then out[#out + 1] = r end
        end
    end
    -- Narrow the choice: features after "the" ("the Rio Grande"); primary
    -- names over alternates ("Red River" is not the Canadian River); a famous
    -- place over small namesakes ("China", not China, Texas) unless a big
    -- place in the book's own countries has the name.
    local function only(test)
        local kept = {}
        for _, r in ipairs(out) do
            if test(r) then kept[#kept + 1] = r end
        end
        if #kept > 0 then out = kept end
    end
    only(rank.named)
    local function home_strong(r)
        return (rank.strong(r) or (res.the and THE_FEATURES[r.kind])) and (not main or main[r.country])
    end
    local any_home_strong = false
    for _, r in ipairs(out) do
        if home_strong(r) then any_home_strong = true end
    end
    -- Only once the book's countries are known: before that, ranking decides.
    if main then
        if any_home_strong then only(home_strong) else only(rank.famous) end
    end
    local preferred = out
    if res.the then
        preferred = {}
        for _, r in ipairs(out) do
            if THE_FEATURES[r.kind] then preferred[#preferred + 1] = r end
        end
        if #preferred == 0 then preferred = out end
    end
    return out, preferred
end

-- A country found under another of its names ("Vietnam" for the Socialist
-- Republic of Vietnam) is shown under the name the book uses.
local function shown(r, text)
    if r.fcode ~= "PCLI" or r.is_primary == 1 then return r end
    local c = {}
    for k, v in pairs(r) do c[k] = v end
    c.name = (r.country_name and r.country_name ~= "") and r.country_name
        or (text:gsub("\226\128\153s$", ""):gsub("'s$", ""))
    return c
end

-- Moves the scan's mentions of norm from old_key to new_key, dropping
-- old_key's place once nothing refers to it.
local function move_scan_mentions(D, norm, old_key, new_key)
    local moved, keep, still = {}, {}, false
    for _, m in ipairs(D.mentions) do
        if m.key == old_key and m.norm == norm and m.source == "scan" then
            moved[#moved + 1] = m
        else
            keep[#keep + 1] = m
            if m.key == old_key then still = true end
        end
    end
    if #moved == 0 then return end
    D.mentions = keep
    for _, m in ipairs(moved) do
        m.key = new_key
        bookdata.add_mention(D, m)
    end
    if not still then
        local named = false
        for _, k in pairs(D.edits.resolved) do if k == old_key then named = true end end
        for _, k in pairs(D.auto_resolved) do if k == old_key then named = true end end
        if not named then D.places[old_key] = nil end
    end
end

-- Adds this text's evidence of people to the book's (D.scan.people): direct
-- evidence, then name pairs where one half is a known person (or a given
-- name) and so the other is too. Scan mentions of words that now count as
-- people are dropped. True if any were.
local function learn_people(D, people, name_pairs, given)
    if not next(people) and not next(name_pairs) then return false end
    D.scan.people = D.scan.people or {}
    local P = D.scan.people
    local before = {}
    local function add(norm, n)
        if before[norm] == nil then before[norm] = P[norm] or 0 end
        P[norm] = (P[norm] or 0) + n
    end
    for norm, n in pairs(people) do add(norm, n) end
    local function person(norm) return given[norm] or (P[norm] or 0) >= scan.PERSON_MIN end
    for key, n in pairs(name_pairs) do
        local a, b = key:match("^(.-)%z(.*)$")
        if a then
            if person(a) and not given[b] then add(b, n)
            elseif person(b) and not given[a] then add(a, n) end
        end
    end
    local now = {}
    for norm, was in pairs(before) do
        if was < scan.PERSON_MIN and P[norm] >= scan.PERSON_MIN and not D.edits.resolved[norm] then
            now[norm] = true
        end
    end
    if not next(now) then return false end
    local keep, dropped = {}, false
    for _, m in ipairs(D.mentions) do
        if m.source == "scan" and now[m.norm] then dropped = true else keep[#keep + 1] = m end
    end
    D.mentions = keep
    for norm in pairs(now) do D.auto_resolved[norm] = nil end
    return dropped
end

-- opts = { ch, base_off, source, ctx, given, strictness, info, common, learn }
-- info: matcher:find's second result (people, lower). common: everyday words
-- (default: common_words). learn: keep this text's evidence (people, the
-- book's countries) in D.scan, for a chapter or whole-book scan.
-- Returns { mentions = n_added, places = n_new, changed = bool }.
function scan.apply(D, results, opts)
    local out = { mentions = 0, places = 0, changed = false }
    local info = opts.info or { people = {}, lower = {} }
    if opts.learn and learn_people(D, info.people or {}, info.pairs or {}, opts.given or {}) then
        out.changed = true
    end
    local main = scan.main_countries(D, results)
    local ctx = {}
    for k, v in pairs(opts.ctx) do ctx[k] = v end
    ctx.main = main
    local o = {
        strictness = opts.strictness or "normal", given = opts.given or {},
        common = opts.common or default_common(), lower = info.lower or {}, main = main,
        on_map = function(key) return D.places[key] ~= nil end,
        people = function(norm)
            local n = (D.scan.people or {})[norm] or 0
            if not opts.learn then n = n + (info.people[norm] or 0) end
            return n
        end,
    }
    -- Short forms of longer names on the map: "dodge" for Dodge City,
    -- "platte" for the Platte River.
    local short = {}
    local function short_of(n)
        local first, rest = n:match("^(%S+) (%S+)$")
        if first and SHORT_ENDINGS[rest] then return first end
    end
    for n, k in pairs(D.auto_resolved) do
        local first = short_of(n)
        if first and D.places[k] then short[first] = short[first] == nil and k or false end
    end
    for n, k in pairs(D.edits.resolved) do
        local first = short_of(n)
        if first and D.places[k] then short[first] = k end
    end
    local function short_form(res, rows)
        local k = short[res.norm]
        if not k or not is_single(res.norm) or o.given[res.norm] or o.common[res.norm] or o.lower[res.norm]
            or o.people(res.norm) >= scan.PERSON_MIN then
            return nil
        end
        for _, r in ipairs(rows) do
            if rank.strong(r) and (not main or main[r.country]) then return nil end
        end
        return k
    end
    for _, res in ipairs(results) do
        local norm = res.norm
        if not D.edits.removed[norm] then
            local key = bookdata.resolved(D, norm)
            if not (key and D.places[key]) then
                key = nil
                local rows, preferred = allowed(res, o)
                local sk = short_form(res, res.rows)
                if sk then
                    key, rows = sk, {}
                end
                if #rows > 0 then
                    -- The sticky automatic pick holds only while one of the
                    -- rows allowed now is that place, and it is in the book's
                    -- own countries or none of those rows is (an early pick,
                    -- before the region was known, gives way).
                    local auto = D.auto_resolved[norm]
                    local home_ok = true
                    if auto and D.places[auto] and main and not main[D.places[auto].country] then
                        for _, r in ipairs(rows) do
                            if main[r.country] then home_ok = false end
                        end
                    end
                    -- "the Guadalupe" names the river: an earlier pick of the
                    -- town gives way. Beside a state or country ("the
                    -- Colorado") it is the river for that mention only.
                    local one_off = false
                    if res.the and single_word(res) and auto and D.places[auto] and not allows(preferred, auto) then
                        local kind = D.places[auto].kind
                        if res.the and (kind == "region" or kind == "country") then
                            one_off = true
                        else
                            home_ok = false
                        end
                    end
                    -- A river picked after "the" keeps the plain mentions too.
                    local kept = auto and D.places[auto] and (allows(rows, auto)
                        or (THE_FEATURES[D.places[auto].kind] and allows(res.rows, auto)))
                    if kept and home_ok and not one_off then
                        key = auto
                    else
                        local sorted = {}
                        for i, r in ipairs(preferred) do sorted[i] = r end
                        rank.sort(sorted, ctx)
                        key = "g" .. sorted[1].id
                        if not D.places[key] then
                            out.places = out.places + 1
                            if opts.learn and sorted[1].country then
                                D.scan.region = D.scan.region or {}
                                local c = sorted[1].country
                                D.scan.region[c] = (D.scan.region[c] or 0) + weight(sorted[1])
                            end
                        end
                        bookdata.add_place(D, shown(sorted[1], res.text))
                        if not one_off then
                            D.auto_resolved[norm] = key
                            if auto and auto ~= key and D.places[auto] and not home_ok then
                                move_scan_mentions(D, norm, auto, key)
                            end
                        end
                        out.changed = true
                    end
                end
            end
            if key then
                local m = { key = key, text = res.text, norm = norm, ch = opts.ch,
                    off = opts.base_off + res.start - 1, source = opts.source }
                local n = #D.mentions
                bookdata.add_mention(D, m)
                if #D.mentions > n then
                    out.mentions = out.mentions + 1
                    out.changed = true
                    -- Every mention is evidence of the book's region: 63
                    -- mentions of Manila make the Philippines one of its own.
                    local c = opts.learn and D.places[key] and D.places[key].country
                    if c and c ~= "" then
                        D.scan.region = D.scan.region or {}
                        D.scan.region[c] = (D.scan.region[c] or 0) + 1
                    end
                elseif holds(D.mentions, m) then
                    out.changed = true -- replaced an earlier copy of the same occurrence
                end
            end
        end
    end
    if out.places > 0 then out.changed = true end
    return out
end

return scan
