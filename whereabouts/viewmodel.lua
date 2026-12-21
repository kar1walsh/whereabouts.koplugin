-- What each view shows of the book data. Pure Lua 5.1.
-- `at` is where the reader is: { pos = { ch, off }, guard = spoiler guard on,
-- chapters = chapters in the book }. A layer saved for another chapter list
-- has positions the guard cannot trust, so with the guard on it stays hidden.
local ai_check = require("whereabouts/ai_check")
local bookdata = require("whereabouts/bookdata")
local geo = require("whereabouts/geo")
local names_in = require("whereabouts/names_in")

local viewmodel = {}

-- Little words left lower case inside a name: "Isle of the Faces".
local SMALL = {}
for w in ("of the and in on upon by at to a an de la le du des di da von van der den al el y"):gmatch("%S+") do
    SMALL[w] = true
end

-- A place name as shown: each word starts with a capital letter, apart from
-- little words inside it. Letters after the first and words joined by hyphens
-- stay as written. Accented first letters (é, ø, î…) get capitals too.
function viewmodel.capitalised(text)
    if type(text) ~= "string" then return text end
    local i = 0
    return (text:gsub("%S+", function(word)
        i = i + 1
        local bare = word:gsub("^[\"'(%[]+", ""):lower()
        if i > 1 and SMALL[bare] then return word end
        -- Skip opening quotes and brackets before the first letter.
        local lead, rest = "", word
        while true do
            local q = rest:match("^[\"'(%[]") or rest:match("^\226\128[\152\156]")
            if not q then break end
            lead, rest = lead .. q, rest:sub(#q + 1)
        end
        -- Accented letters à to þ (UTF-8 C3 A0–BE, not ÷) are 32 below as capitals.
        local b1, b2 = rest:byte(1, 2)
        if b1 == 0xC3 and b2 and b2 >= 0xA0 and b2 <= 0xBE and b2 ~= 0xB7 then
            return lead .. string.char(0xC3, b2 - 0x20) .. rest:sub(3)
        end
        return lead .. rest:gsub("^[a-z]", string.upper)
    end))
end

-- A name that stands in capitals, as in a heading, is written as the place's own.
local function label_of(text, place)
    local name = place.name or ""
    return viewmodel.capitalised(text ~= name and text == name:upper() and name or text)
end

-- One pin per place, in order of first mention, labelled as first written.
function viewmodel.pins(D, mentions)
    local by_key, pins = {}, {}
    for _, m in ipairs(mentions) do
        local place = D.places[m.key]
        if place then
            local pin = by_key[m.key]
            if not pin then
                -- offline: nothing but the offline scan says so.
                pin = { place = place, count = 0, label = label_of(m.text, place), offline = true }
                by_key[m.key] = pin
                pins[#pins + 1] = pin
            end
            -- The scan finding a word the reader also looked up counts once.
            local last = pin.last
            if not (last and last.norm == m.norm and last.ch == m.ch
                and bookdata.layer(last) ~= bookdata.layer(m)
                and math.abs(last.off - m.off) <= bookdata.DUP_WINDOW) then
                pin.count = pin.count + math.max(1, tonumber(m.times) or 1)
            end
            pin.last = m
            pin.offline = pin.offline and m.source == "scan" or nil
            -- Where the place first comes up in the book, for the story order.
            local first = pin.first
            if tonumber(m.ch) and (not first or m.ch < first.ch or m.ch == first.ch and (m.off or 0) < (first.off or 0)) then
                pin.first = { ch = m.ch, off = m.off or 0 }
            end
        end
    end
    return pins
end

-- What Gemini placed although its own name for it says it is no place: "1st
-- Cavalry Division (United States)", "The New York Times". Only the last word
-- before a comma or bracket counts, so "Division Street" stays.
local NOT_PLACES = {}
for w in ([[division regiment battalion brigade infantry cavalry platoon squadron company airborne
    marines command registration times newspaper magazine airlines tribe people]]):gmatch("%S+") do
    NOT_PLACES[w] = true
end

-- A bare compass direction ("East", "south-west") is where someone went, not
-- a place; "the North" is left alone, as a story's region can be called that.
local function direction(name)
    local a, b = name:match("^(%a+)[%s%-]*(%a*)$")
    local main = { north = true, south = true, east = true, west = true }
    if not a or not main[a] then return false end
    return b == "" or (a == "north" or a == "south") and (b == "east" or b == "west")
end

function viewmodel.not_a_place(place)
    if not place.ai then return false end
    local name = (place.name or ""):lower()
    if direction(name) then return true end
    if place.fictional then return false end
    if name:find("military unit", 1, true) or name:find("helicopter", 1, true) or name:find("aircraft", 1, true)
        or name:find("^boeing ") then return true end
    return NOT_PLACES[name:match("^[^,%(]*"):match("(%a+)%s*$") or ""] == true
end

local function trusted(D, m, at)
    if not at.guard then return true end
    if m.source == "scan" then return not bookdata.list_changed(D, "offline", at.chapters) end
    if m.source == "ai" then return not bookdata.list_changed(D, "ai", at.chapters) end
    return true
end

-- The mentions the reader may see on the map, in text order: what Gemini
-- confirmed and the names the reader chose. which = "offline": everything but
-- Gemini's results instead (what an offline scan counts). With at.offline also the
-- matches of Scan Book Offline, where Gemini has not scanned the chapter and the
-- reader has not decided about the name: for showing, never as evidence.
-- With at.on_map not the places the reader hid from the map.
function viewmodel.visible(D, at, which)
    local out, refused = {}, D.ai and D.ai.not_places -- what the final check took out
    local offline = at.offline and D.scan.offline and not bookdata.list_changed(D, "offline", at.chapters)
    local by_ai = not bookdata.list_changed(D, "ai", at.chapters) and D.ai and D.ai.done or {}
    for _, m in ipairs(bookdata.visible(D, at.pos, at.guard)) do
        local ai = bookdata.layer(m) == "ai"
        local chosen = m.norm ~= nil and bookdata.choice(D, m.norm) == m.key
        local place = D.places[m.key]
        if ai and not chosen and (place and viewmodel.not_a_place(place)
            or refused and refused[ai_check.id(m.key, m.norm)]) then ai = false end
        local wanted
        if which == "offline" then wanted = bookdata.layer(m) ~= "ai"
        else
            wanted = ai or chosen or (offline and m.source == "scan" and not by_ai[m.ch]
                and not bookdata.is_removed(D, m.norm) and bookdata.choice(D, m.norm) == nil)
        end
        if wanted and at.on_map and bookdata.is_hidden(D, m.key) then wanted = false end
        if wanted and trusted(D, m, at) then out[#out + 1] = m end
    end
    return out
end

-- at, for a map: without the places hidden from it.
function viewmodel.on_map(at)
    local out = {}
    for k, v in pairs(at) do out[k] = v end
    out.on_map = true
    return out
end

-- The pins of the book map.
function viewmodel.book_map(D, at)
    local pins = viewmodel.pins(D, viewmodel.visible(D, at))
    -- Places the reader chose with no position in the text (looked up in a PDF).
    local known, names = {}, {}
    for _, m in ipairs(D.mentions) do known[m.key] = true end
    for norm in pairs(D.edits.chosen) do names[#names + 1] = norm end
    table.sort(names)
    for _, norm in ipairs(names) do
        local key = bookdata.choice(D, norm)
        if key and not known[key] and not (at.on_map and bookdata.is_hidden(D, key)) then
            known[key] = true
            pins[#pins + 1] = { place = D.places[key], count = 0, label = viewmodel.capitalised(D.places[key].name) }
        end
    end
    return pins
end

-- The visible mentions in the chapter being read.
function viewmodel.chapter_mentions(D, at)
    local out = {}
    for _, m in ipairs(viewmodel.visible(D, at)) do
        if m.ch == at.pos.ch then out[#out + 1] = m end
    end
    return out
end

-- The places named in the page's own text, in order: { { key } }. A scan
-- records a name about once a chapter, so the page is searched for the names
-- already on the map. A name used for two places is the one mentioned last.
function viewmodel.page_mentions(D, at, text)
    text = names_in.one_spaced(text)
    local keys, names = {}, {}
    for _, m in ipairs(viewmodel.visible(D, at)) do
        local name = names_in.one_spaced(m.text or "")
        if #name > 1 and D.places[m.key] then
            if not keys[name] then names[#names + 1] = name end
            keys[name] = m.key
        end
    end
    local out = {}
    for _, hit in ipairs(names_in.find(text, names)) do out[#out + 1] = { key = keys[hit.name], from = hit.from, to = hit.to } end
    return out
end

-- Those of pins (from book_map) that mentions are about.
function viewmodel.pins_of(pins, mentions)
    local here, out = {}, {}
    for _, m in ipairs(mentions) do here[m.key] = true end
    for _, pin in ipairs(pins) do
        if here[pin.place.key] then out[#out + 1] = pin end
    end
    return out
end

-- The pins (from book_map, left as they are) of the page, the chapter or the book
-- (scope), counted there. page: from page_mentions. A scan may have saved fewer
-- mentions than the page has, so no count is below that of a smaller scope.
function viewmodel.counted(D, at, pins, page, scope)
    local on_page, in_chapter = {}, {}
    for _, m in ipairs(page) do on_page[m.key] = (on_page[m.key] or 0) + 1 end
    for _, pin in ipairs(viewmodel.pins(D, viewmodel.chapter_mentions(D, at))) do in_chapter[pin.place.key] = pin.count end
    local out = {}
    for _, pin in ipairs(pins) do
        local key = pin.place.key
        local count = on_page[key] or 0
        if scope ~= "page" then count = math.max(count, in_chapter[key] or 0) end
        if scope == "book" then count = math.max(count, pin.count or 0) end
        if scope == "book" or count > 0 then
            local copy = {}
            for k, v in pairs(pin) do copy[k] = v end
            copy.count = count
            out[#out + 1] = copy
        end
    end
    return out
end

-- The part of the world most of mentions are in: the pins within AREA_KM of
-- one of them. Of equals, the one with the latest mention. nil: all of pins.
-- Also returns whether more than half of mentions are there, and the pin it is around.
viewmodel.AREA_KM = 1000
function viewmodel.main_area(pins, mentions)
    local weight, latest = {}, {}
    for i, m in ipairs(mentions) do
        weight[m.key], latest[m.key] = (weight[m.key] or 0) + 1, i
    end
    local best, best_sum, best_latest, centre = nil, 0, 0, nil
    for _, c in ipairs(pins) do
        local near, sum, last = {}, 0, 0
        for _, pin in ipairs(pins) do
            if geo.distance_km(c.place.lat, c.place.lon, pin.place.lat, pin.place.lon) <= viewmodel.AREA_KM then
                near[#near + 1] = pin
                sum = sum + (weight[pin.place.key] or 0)
                last = math.max(last, latest[pin.place.key] or 0)
            end
        end
        if sum > best_sum or sum == best_sum and last > best_latest then
            best, best_sum, best_latest, centre = near, sum, last, c
        end
    end
    if not best or #best == #pins then return nil, false, centre end
    return best, best_sum * 2 > #mentions, centre
end

-- story, and the other pins within AREA_KM of centre: a place known from before
-- belongs to the story as soon as the text names it, even when the scan's own
-- mention in this chapter is further on (it can stand where its passage ends).
function viewmodel.with_near(story, pins, centre)
    if not centre then return story end
    local has, out = {}, {}
    for i, pin in ipairs(story) do has[pin.place.key], out[i] = true, pin end
    for _, pin in ipairs(pins) do
        if not has[pin.place.key] and geo.distance_km(centre.place.lat, centre.place.lon,
            pin.place.lat, pin.place.lon) <= viewmodel.AREA_KM then out[#out + 1] = pin end
    end
    return out
end

-- The place of pins mentioned last: on the page, or else before its end.
function viewmodel.latest(D, at, pins, page)
    local by_key = {}
    for _, pin in ipairs(pins) do by_key[pin.place.key] = pin.place end
    for i = #page, 1, -1 do
        if by_key[page[i].key] then return by_key[page[i].key] end
    end
    local visible = viewmodel.visible(D, at)
    for i = #visible, 1, -1 do
        local m = visible[i]
        if by_key[m.key] and not bookdata.before(at.pos, m) then return by_key[m.key] end
    end
    return nil
end

-- For the place card: the chapter the place first comes up in, and a quote the
-- reader has come to.
function viewmodel.details(key, mentions, at)
    local out = {}
    for _, m in ipairs(mentions) do
        if m.key == key then
            out.ch = out.ch or m.ch
            local ahead = at and at.guard and m.quote_off and bookdata.before(at.pos, { ch = m.ch, off = m.quote_off })
            out.quote = out.quote or not ahead and m.quote or nil
        end
    end
    return out
end

-- The place Gemini confirmed for a name, when it is one place only.
function viewmodel.ai_place(D, norm, at)
    local key
    for _, m in ipairs(viewmodel.visible(D, at)) do
        if bookdata.same_name(m.norm, norm) and bookdata.layer(m) == "ai" then
            if key and key ~= m.key then return nil end
            key = m.key
        end
    end
    return key and D.places[key] and key or nil
end

-- Needs review: { guesses, unresolved, lookups, count }. Each entry: { group,
-- norm, text, key (its saved place, if any), ch, count, quote }.
function viewmodel.review(D, at)
    local out = { guesses = {}, unresolved = {}, lookups = {} }
    local function settled(norm)
        return bookdata.is_removed(D, norm) or bookdata.choice(D, norm) ~= nil
    end
    local function add(index, entry)
        local e = index[entry.norm]
        if e then
            e.count = e.count + 1
        else
            entry.count = 1
            index[entry.norm] = entry
            table.insert(out[entry.group], entry)
        end
    end

    local done = not bookdata.list_changed(D, "ai", at.chapters) and D.ai and D.ai.done or {}
    local visible, guesses = bookdata.visible(D, at.pos, at.guard), {}
    for _, m in ipairs(visible) do
        if m.norm and bookdata.layer(m) == "offline" and not done[m.ch] and not settled(m.norm)
            and trusted(D, m, at) then
            add(guesses, { group = "guesses", norm = m.norm, text = m.text, key = m.key, ch = m.ch })
        end
    end

    -- Gemini's one place for each name (false: several), found in one pass.
    local ai_key
    local function confirmed_at(norm)
        if not ai_key then
            ai_key = {}
            for _, m in ipairs(viewmodel.visible(D, at)) do
                if m.norm and bookdata.layer(m) == "ai" then
                    local n = m.norm:gsub("^the (.)", "%1")
                    if ai_key[n] == nil then ai_key[n] = m.key elseif ai_key[n] ~= m.key then ai_key[n] = false end
                end
            end
        end
        return ai_key[(norm:gsub("^the (.)", "%1"))]
    end

    if not (at.guard and bookdata.list_changed(D, "ai", at.chapters)) then
        local names, chs = {}, {}
        for ch in pairs(D.ai and D.ai.unresolved or {}) do chs[#chs + 1] = ch end
        table.sort(chs)
        for _, ch in ipairs(chs) do
            for _, u in ipairs(D.ai.unresolved[ch]) do
                -- A name Gemini passed over here but placed elsewhere is on the map already.
                local placed = (u.why == "skipped" or u.why == "rejected" or u.why == "alone") and confirmed_at(u.norm) ~= nil
                -- Characters are not worth asking about.
                local character = u.why == "person" or u.why == "vessel" or (D.ai.characters and D.ai.characters[u.norm] or 0) >= bookdata.MIN_SIGNS
                if not placed and not character and not settled(u.norm) and not (at.guard and bookdata.before(at.pos, { ch = ch, off = u.off })) then
                    local ahead = at.guard and u.quote_off and bookdata.before(at.pos, { ch = ch, off = u.quote_off })
                    add(names, { group = "unresolved", norm = u.norm, text = u.name, ch = ch, quote = not ahead and u.quote or nil,
                        why = u.why })
                end
            end
        end
    end

    -- A lookup with no position was made in a book without chapters.
    local first, hidden = {}, {}
    for _, m in ipairs(visible) do
        if m.norm and bookdata.layer(m) ~= "ai" then first[m.norm] = first[m.norm] or m end
    end
    for _, m in ipairs(D.mentions) do
        if m.norm and bookdata.layer(m) ~= "ai" and not first[m.norm] then hidden[m.norm] = true end
    end
    for norm, key in pairs(D.edits.resolved) do
        if D.places[key] and not settled(norm) and (first[norm] or not hidden[norm])
            and confirmed_at(norm) ~= key then
            local m = first[norm]
            out.lookups[#out.lookups + 1] = { group = "lookups", norm = norm, key = key, count = 1,
                text = m and m.text or norm, ch = m and m.ch }
        end
    end
    table.sort(out.lookups, function(a, b) return a.norm < b.norm end)
    out.count = #out.guesses + #out.unresolved + #out.lookups
    return out
end

return viewmodel
