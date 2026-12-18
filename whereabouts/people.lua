-- Tells from the words round a name that it is a person ("Bob Allen",
-- "Shanghai Pierce") or a people ("the Apache", "a Delaware scout") rather
-- than a place. Used on what Gemini says is a place: a doubt only sends the
-- name to Needs review. Pure Lua 5.1.
local fold = require("whereabouts/fold")
local rank = require("whereabouts/rank")

local people = {}

local function set(words)
    local out = {}
    for w in words:gmatch("%S+") do out[w] = true end
    return out
end

local CUES = set("in at to from near toward towards into through across outside past beyond around via reached visited")

local TITLES = set("mr mrs ms miss dr doctor captain capt general gen colonel col major sergeant sgt lieutenant lt "
    .. "corporal private admiral commander president governor senator judge marshal sheriff father sister brother "
    .. "uncle aunt lord lady sir mister widow")

-- A word that makes a place of the name before it: "Cheyenne River".
local PLACE_WORDS = set("river creek city town county country territory state province nation lands land reservation "
    .. "agency valley valleys mountain mountains mount hills range peak pass bay lake island islands isle fort street "
    .. "road avenue square bridge station beach falls springs forest desert plains coast harbor harbour port crossing "
    .. "junction village north south east west flats heights meadows butte buttes ridge hollow")

-- Peoples whose name a town, county or river also has.
local PEOPLES = set("apache apaches arapaho arapahoe arikara assiniboine blackfeet blackfoot caddo cherokee cheyenne "
    .. "cheyennes chickasaw chippewa choctaw comanche comanches cree creek creeks crow crows hopi huron iroquois kickapoo "
    .. "kiowa kiowas lakota mandan miami modoc mohawk mohave mojave navaho navajo nez omaha oneida onondaga osage oto "
    .. "ottawa paiute pawnee pawnees pima ponca pueblo santee seminole seneca shawnee shoshone sioux teton tonkawa ute utes "
    .. "wichita winnebago yakima yankton yuma zuni aztec maya inca zulu masai maasai ashanti hausa tuareg berber")
-- Of those, towns and states known better than the people: only "a Delaware",
-- "the Omaha" and the like are in doubt.
local TOWN_FIRST = set("miami omaha ottawa pueblo wichita yuma seneca huron oneida creek crow yakima delaware dakota")
local ONE_OF = set("a an any some every no two three several many few")

local LETTER = "[%w\128-\255'%-]"

local function capital(word) return word ~= nil and word:find("^%u") ~= nil end

-- The words just before and after bytes a..b, when only spaces lie between.
local function neighbours(text, a, b)
    local before, dot = text:sub(math.max(1, a - 60), a - 1):match("(" .. LETTER .. "+)(%.?)[ \t]+$")
    local after = text:sub(b + 1, b + 60):match("^[ \t]+(" .. LETTER .. "+)")
    if before and dot == "." and not TITLES[before:lower()] then before = nil end
    return before, after
end

-- Calls fn(a, b) for each place from..to where text has name as whole words,
-- until it returns true. Returns whether it did.
local function each(text, name, from, to, fn)
    local pattern = "%f[%w\128-\255]" .. name:gsub("%p", "%%%0") .. "%f[^%w\128-\255]"
    -- Dashes, curly quotes and the like are not letters: "town—Miller Flats".
    -- Blanked byte for byte, so the places found are the same in text.
    local plain = text:gsub("\226\128[\128-\191]", "   "):gsub("\194[\160-\191]", "  ")
    local a, b = plain:find(pattern, from)
    while a and b <= to do
        if fn(a, b) then return true end
        a, b = plain:find(pattern, b + 1)
    end
    return false
end

-- Why the name at bytes a..b of text may not be a place: "person", "people"
-- or nil. ctx: given (known first names), common (everyday words), fold,
-- lookup(norm) -> database rows. row: the place it would be pinned to, if
-- known; type: what Gemini says it is.
function people.doubt(text, a, b, ctx, row, type)
    local name = text:sub(a, b)
    local norm = ctx.fold(fold.strip_possessive(name))
    local before, after = neighbours(text, a, b)
    -- "Bob's Allen" and "Allen's Pierce" are two things.
    if before and before:find("s$") and fold.strip_possessive(before) ~= before then before = nil end
    local b_norm, a_norm = before and ctx.fold(before) or "", after and ctx.fold(after) or ""
    if PLACE_WORDS[a_norm] or PLACE_WORDS[norm:match("(%S+)$") or ""] and norm:find(" ", 1, true) then return nil end

    if not (type == "river" and b_norm == "the") and (PEOPLES[norm] or TOWN_FIRST[norm]) then
        if ONE_OF[b_norm] or b_norm == "the" then return "people" end
        if not TOWN_FIRST[norm] and not CUES[b_norm] then return "people" end
    end

    -- "Abilene Kansas", "Paris France": the region it lies in.
    local function region(word)
        if not row or word == "" then return false end
        return (" " .. ctx.fold((row.admin1 or "") .. " " .. (row.country_name or "")) .. " "):find(" " .. word .. " ", 1, true) ~= nil
    end
    local function first_name(word) return ctx.given[word] and not ctx.common[word] end
    if capital(before) and (TITLES[b_norm] or first_name(b_norm)) then return "person" end
    if capital(after) and not region(a_norm) then
        if first_name(a_norm) or first_name(norm) then return "person" end
    end
    -- Two unrelated place names side by side are one name: "Shanghai Pierce".
    -- ("Texas Rangers" still says Texas.)
    local area = row and (row.kind == "region" or row.kind == "country")
    local function other_place(word, w_norm)
        return capital(word) and #w_norm >= 3 and not ctx.common[w_norm] and not PLACE_WORDS[w_norm] and not region(w_norm)
            and ctx.lookup(w_norm)[1] ~= nil
    end
    if not area and not norm:find(" ", 1, true) and (other_place(before, b_norm) or other_place(after, a_norm)) then
        return "person"
    end
    return nil
end

-- Whether the name is part of a longer one Gemini rejected in this chapter:
-- "Aus" of "Aus Frank".
local function of_rejected(norm, rejected)
    for long in pairs(rejected or {}) do
        local last = long:match(" (%S+)$")
        if last and not PLACE_WORDS[last] and (last == norm or long:sub(1, #norm + 1) == norm .. " ") then return true end
    end
    return false
end

-- "word" when a town's name may be something else here: an everyday word, a
-- short form of a name the town also has ("Aus" for Austin), or the start of a
-- longer name ("Hell Bitch"). Any use in the chapter after a word like "in" or
-- "to" settles it as a place.
local function weak_doubt(text, name, from, to, ctx, row, type)
    local norm = ctx.fold(fold.strip_possessive(name))
    local town = row and row.kind == "town" or (not row and type == "town")
    if not town or norm:find(" ", 1, true) then return nil end
    local doubt = ctx.common[norm] == true
    if row and #norm <= 4 and not (" " .. ctx.fold(row.name or "") .. " "):find(" " .. norm .. " ", 1, true) then doubt = true end
    local region = row and " " .. ctx.fold((row.admin1 or "") .. " " .. (row.country_name or "")) .. " " or ""
    local function longer(a, b)
        local _, after = neighbours(text, a, b)
        local w = after and ctx.fold(after) or ""
        return capital(after) and w:match("^%S+") ~= "i" and not PLACE_WORDS[w] and not region:find(" " .. w .. " ", 1, true)
    end
    local alone = false
    each(text, name, from, to, function(a, b)
        alone = not longer(a, b)
        return alone
    end)
    if not doubt and alone then return nil end
    local settled = each(text, name, 1, #text, function(a, b)
        local before = neighbours(text, a, b)
        return before ~= nil and CUES[before:lower()] == true and not longer(a, b)
    end)
    return not settled and "word" or nil
end

-- The same for a name in the passage from..to of a chapter's text: nil when
-- any of its uses there reads as a place. A surname alone ("Allen") is in
-- doubt when the chapter also has the person ("Bob Allen"), or Gemini rejected
-- a longer name it belongs to (ctx.rejected: norms).
function people.in_passage(text, name, from, to, ctx, row, type)
    name = name:gsub("^[Tt]he ", "")
    local why, clear, cue
    each(text, name, from, to, function(a, b)
        local doubt = people.doubt(text, a, b, ctx, row, type)
        if doubt then why = why or doubt else clear = true end
        local before = not doubt and neighbours(text, a, b)
        if before and CUES[before:lower()] then cue = true end
        return cue
    end)
    if not clear then return why end
    if name:find(" ", 1, true) then return nil end
    if cue then return weak_doubt(text, name, from, to, ctx, row, type) end
    local area = row and (row.kind == "region" or row.kind == "country")
    if not area and of_rejected(ctx.fold(fold.strip_possessive(name)), ctx.rejected) then return "person" end
    local person = each(text, name, 1, #text, function(a, b)
        local before, after = neighbours(text, a, b)
        local w = before and ctx.fold(before) or ""
        return capital(before) and (TITLES[w] or (ctx.given[w] and not ctx.common[w]))
            and not PLACE_WORDS[after and after:lower() or ""]
    end)
    return person and "person" or weak_doubt(text, name, from, to, ctx, row, type)
end

-- What people do and towns do not, after the name ("Elmira said") or, for the
-- last group, before it ("said Elmira", "call her Maria", "old man Darton").
local DOES = set("said says asked asks replied answered thought knew wanted told shouted yelled hollered nodded smiled "
    .. "grinned laughed chuckled shrugged sighed whispered muttered mumbled cried wept frowned stared glanced sat walked "
    .. "slept woke ate drank spoke talked listened remembered wondered decided realized realised hoped wished loved hated "
    .. "admitted agreed insisted noticed watched tried stepped leaned squatted mounted dismounted rode trotted didn't couldn't")
local DID = set("said says asked asks replied answered told shouted yelled whispered muttered cried him her man")

-- A place word in the name itself makes it a place: "Fort Benton".
local IN_NAME = set("canyon gulch prairie ranch territory")
-- People are never "in" or "into" one another; they are "at", "near" and the rest.
local INSIDE = set("in into")
-- "sailed for Constantinople", but not "waited for Clara".
local SET_OUT = set("sailed bound headed heading left leaving started starting off made")
-- What "the" alone before a name says it is: "the Brazos", "the Bighorns".
local WITH_THE = { river = true, region = true, mountain = true, lake = true, island = true, pass = true }

-- Whether a word like "in" or "to" leads to the name at byte a: just before it,
-- or before "the" or a list of names it is in ("in Ogallala or Deadwood").
local function led_to(text, a, cues)
    local words = {}
    local before = text:sub(math.max(1, a - 80), a - 1):match("([^%.;:!%?\r\n]*)$")
    for w in before:gmatch("[^ \t]+") do words[#words + 1] = w end
    local i, listed = #words, false
    while i > 0 do
        local w = words[i]
        local plain_w = w:gsub(",$", "")
        if plain_w == "and" or plain_w == "or" or (i == #words and w:find(",$")) then listed = true end
        if plain_w == "for" then return cues == CUES and SET_OUT[(words[i - 1] or ""):lower()] == true end
        if plain_w == "of" then return cues == CUES and PLACE_WORDS[(words[i - 1] or ""):lower()] == true end
        if cues[plain_w:lower()] then return w == plain_w end
        if not (plain_w == "the" or plain_w == "and" or plain_w == "or" or (listed and capital(w))) then return false end
        i = i - 1
    end
    return false
end

local function possessive(text, b)
    return text:sub(b + 1, b + 4):find("^'s%f[%W]") ~= nil or text:sub(b + 1, b + 4):find("^\226\128\153s") ~= nil
end

-- How often text has the name as someone who speaks or acts, or with a first
-- name or title before it.
function people.signs(text, name, ctx)
    name = name:gsub("^[Tt]he ", "")
    local n = 0
    if not text:find(name, 1, true) then return 0 end
    each(text, name, 1, #text, function(a, b)
        local before, after = neighbours(text, a, b)
        local w = before and ctx.fold(before) or ""
        after = after and after:gsub("\226\128\153", "'")
        if (after and DOES[after]) or (before and DID[before])
            or (capital(before) and (TITLES[w] or (ctx.given[w] and not ctx.common[w]))
                and not PLACE_WORDS[after and after:lower() or ""]) then n = n + 1 end
        return false
    end)
    return n
end

-- Whether a text is plainly not English: long, and next to no "the" in it.
local seen, answer
function people.foreign(text)
    if #text < 2000 then return false end
    if text ~= seen then
        local _, n = text:lower():gsub("%f[%w\128-\255]the%f[^%w\128-\255]", "")
        seen, answer = text, n < #text / 1000
    end
    return answer
end

-- A ship named after a place is not the place. Its modern name is a ship's
-- ("RMS China"), or the passage puts the name in quotation marks beside a ship
-- word: "a passenger by the 'Rangoon'", "the 'China'—the only steamer".
local SHIP = set("rms ss hms uss sms mv ms ps hmas hmcs")
local SHIP_WORDS = set("steamer steamers steamship steamships ship ships vessel vessels boat liner packet "
    .. "frigate schooner yacht clipper aboard passenger passengers crew")
local OPEN = { ["'"] = true, ['"'] = true, ["\226\128\152"] = true, ["\226\128\156"] = true }
local CLOSE = { ["'"] = true, ['"'] = true, ["\226\128\153"] = true, ["\226\128\157"] = true }

local function in_quotation_marks(quote, name)
    local from = 1
    while true do
        local a, b = quote:find(name, from, true)
        if not a then return false end
        local before = quote:sub(math.max(1, a - 3), a - 1)
        local after = quote:sub(b + 1, b + 4):gsub("^[,%.!%?;:]", "")
        if (OPEN[before:sub(-1)] or OPEN[before]) and (CLOSE[after:sub(1, 1)] or CLOSE[after:sub(1, 3)]) then
            return true
        end
        from = b + 1
    end
end

function people.vessel(quote, name, modern, fold_text)
    local first = fold_text(modern or ""):match("^(%S+) ")
    if first and SHIP[first] then return true end
    if not in_quotation_marks(quote, name) then return false end
    for w in fold_text(quote):gmatch("%S+") do
        if SHIP_WORDS[w] then return true end
    end
    return false
end

-- A person by title, "Lord Albemarle", "Captain Speedy"; not "Lord Howe Island".
function people.titled(name, fold_text)
    local words = {}
    for w in fold_text(name):gmatch("%S+") do words[#words + 1] = w end
    if #words < 2 or not TITLES[words[1]] then return false end
    for i = 2, #words do
        if PLACE_WORDS[words[i]] or IN_NAME[words[i]] then return false end
    end
    return true
end

-- Why nothing in a chapter shows that a name is a place: "person", "alone" (no
-- "in", "to" or the like before it, and no region after it), or nil. Countries,
-- states and big cities need no such word. known: the name is on the map from
-- another chapter; character: it is a character of the book.
function people.unsupported(text, name, ctx, row, type, known, character)
    name = name:gsub("^[Tt]he ", "")
    local norm = ctx.fold(fold.strip_possessive(name))
    if row and (row.fcode == "PCLI" or row.fcode == "ADM1") then return nil end
    for w in norm:gmatch("%S+") do
        if norm ~= w and (PLACE_WORDS[w] or IN_NAME[w]) then return nil end
    end
    local person = character or people.signs(text, name, ctx) > 0
    if not person and (known or norm:find(" ", 1, true) or (row and rank.strong(row))) then return nil end
    local regions = row and " " .. ctx.fold((row.admin1 or "") .. " " .. (row.country_name or "")) .. " " or " "
    local shown = each(text, name, 1, #text, function(a, b)
        if possessive(text, b) then return false end
        local before, after = neighbours(text, a, b)
        local region = text:sub(b + 1, b + 40):match("^,?[ \t]+(%u" .. LETTER .. "+)")
        if region and regions:find(" " .. ctx.fold(region) .. " ", 1, true) then return true end
        if after and PLACE_WORDS[after:lower()] then return true end
        if led_to(text, a, person and INSIDE or CUES) then return true end
        return not person and before == "the" and WITH_THE[row and row.kind or type] == true and not ctx.common[norm]
    end)
    if shown then return nil end
    -- The words looked for are English ones: in another language they prove nothing.
    if not person and people.foreign(text) then return nil end
    return character and "person" or "alone"
end

return people
