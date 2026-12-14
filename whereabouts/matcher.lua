-- Offline place-name matcher: finds gazetteer names in running book text.
-- Pure Lua 5.1 arithmetic (no ffi, bit or jit). Text is UTF-8; start/stop are
-- 1-based byte offsets into the original text.
local M = {}

local byte, sub, lower = string.byte, string.sub, string.lower

local CONNECTORS = {}
for w in ("of de la le du del des da do von van der upon on en y al el"):gmatch("%S+") do
    CONNECTORS[w] = true
end

-- Words just before a place that mark it as one: "in Ogallala", "to Ogallala".
local CUES = {}
for w in ("in at to from near toward towards into through across outside past beyond around via "
    .. "reached visited"):gmatch("%S+") do
    CUES[w] = true
end

-- Verbs that put a person just after or before them: "Lorena said",
-- "said Roscoe", and "said to Dixon" (where "to" is no place cue).
local PERSON_VERBS = {}
for w in ("said says asked asks replied answered told tells yelled shouted whispered muttered "
    .. "thought laughed smiled grinned sighed nodded cried added insisted admitted remarked "
    .. "exclaimed inquired agreed repeated explained turned talked spoke waved wrote gave handed "
    .. "listened"):gmatch("%S+") do
    PERSON_VERBS[w] = true
end

-- Capitalised words that start sentences rather than names: never part of a
-- longer name ("When Texas joined").
local STARTERS = {}
for w in ("the a an and but or so then when while if as at in on to from of for with by after "
    .. "before he she it they we i you his her its their our my your this that these those there "
    .. "here what where why how who all some no yes oh well now once still yet just even only "
    .. "maybe perhaps not"):gmatch("%S+") do
    STARTERS[w] = true
end

-- Abbreviations whose full stop does not end a name: "St. Louis".
local ABBREVIATIONS = { St = true, Ste = true, Ft = true, Mt = true, Pt = true }

local TITLES = {}
for w in ("Mr Mrs Ms Miss Dr Captain Capt General Gen Colonel Col Major Sergeant Sgt "
    .. "Lieutenant Lt Father Mother Sister Brother Uncle Aunt Saint St"):gmatch("%S+") do
    TITLES[w] = true
end

-- Decode the UTF-8 character at byte i. Returns codepoint, next index.
-- Invalid bytes decode as themselves (one byte), which classifies as a letter.
local function decode(s, i)
    local b1 = byte(s, i)
    if b1 < 0x80 then return b1, i + 1 end
    local n, cp
    if b1 >= 0xC2 and b1 <= 0xDF then n, cp = 1, b1 - 0xC0
    elseif b1 >= 0xE0 and b1 <= 0xEF then n, cp = 2, b1 - 0xE0
    elseif b1 >= 0xF0 and b1 <= 0xF4 then n, cp = 3, b1 - 0xF0
    else return b1, i + 1 end
    for k = 1, n do
        local b = byte(s, i + k)
        if not b or b < 0x80 or b > 0xBF then return b1, i + 1 end
        cp = cp * 64 + (b - 0x80)
    end
    return cp, i + n + 1
end

-- Kinds: "space" (and punctuation) break tokens; "apos" and "hyphen" are kept
-- only inside a word; everything else is a letter.
local function classify(cp)
    if cp < 0x80 then
        if cp == 39 then return "apos" end
        if cp == 45 then return "hyphen" end
        if (cp >= 48 and cp <= 57) or (cp >= 65 and cp <= 90) or (cp >= 97 and cp <= 122) then
            return "letter"
        end
        return "space"
    end
    if cp == 0x2019 then return "apos" end
    if cp == 0xA0 or cp == 0xA1 or cp == 0xAB or cp == 0xBB or cp == 0xBF
        or (cp >= 0x2000 and cp <= 0x206F) then
        return "space"
    end
    return "letter"
end

local function is_capital(cp)
    if cp >= 65 and cp <= 90 then return true end
    if cp >= 0xC0 and cp <= 0xDE and cp ~= 0xD7 then return true end
    if cp >= 0x100 and cp <= 0x137 then return cp % 2 == 0 end
    if cp >= 0x139 and cp <= 0x148 then return cp % 2 == 1 end
    if cp >= 0x14A and cp <= 0x177 then return cp % 2 == 0 end
    if cp == 0x178 then return true end
    return cp >= 0x179 and cp <= 0x17E and cp % 2 == 1
end

-- Is the token all capitals (two or more letters, no lowercase)? Chapter
-- openings set in capitals are not names.
local function all_caps(t)
    return #t >= 2 and not t:find("%l") and t:find("%u%u") ~= nil
end

-- Split text into tokens { s=, e=, text=, cap= }.
local function tokenize(text)
    local tokens, n = {}, 0
    local len = #text
    local i, cur_s, cur_e, cur_cap = 1, nil, nil, false
    local function close()
        if cur_s then
            n = n + 1
            local t = sub(text, cur_s, cur_e)
            tokens[n] = { s = cur_s, e = cur_e, text = t, cap = cur_cap and not all_caps(t) }
            cur_s = nil
        end
    end
    while i <= len do
        local cp, nxt = decode(text, i)
        local kind = classify(cp)
        if kind == "apos" or kind == "hyphen" then
            local keep = false
            if cur_s and nxt <= len then
                keep = classify((decode(text, nxt))) == "letter"
            end
            if keep then cur_e = nxt - 1 else close() end
        elseif kind == "letter" then
            if not cur_s then cur_s, cur_cap = i, is_capital(cp) end
            cur_e = nxt - 1
        else
            close()
        end
        i = nxt
    end
    close()
    return tokens
end

-- Does the multi-byte sequence `seq` end at byte i of text?
local function ends_with(text, i, seq)
    local l = #seq
    return i - l >= 0 and sub(text, i - l + 1, i) == seq
end

local LINE_BREAKS = { "\n", "\r", "\226\128\168", "\226\128\169" }
local SPACES = { " ", "\t", "\194\160" }
local CLOSERS = { '"', ")", "]", "\226\128\157", "\226\128\153" }
local OPENERS_AND_STOPS = { ".", "!", "?", '"', ":", "\226\128\156" }

-- Returns the length of the first of `seqs` ending at byte i, or nil.
local function ending(text, i, seqs)
    for _, q in ipairs(seqs) do
        if ends_with(text, i, q) then return #q end
    end
end

-- Does the token starting at byte `pos` begin a sentence?
local function starts_sentence(text, pos)
    local i = pos - 1
    while i >= 1 do
        if ending(text, i, LINE_BREAKS) then return true end
        local l = ending(text, i, SPACES)
        if not l then break end
        i = i - l
    end
    if i < 1 then return true end
    if ending(text, i, OPENERS_AND_STOPS) then return true end
    -- A closing quote or bracket after the full stop: `"Fine." Florence left.`
    while true do
        local l = ending(text, i, CLOSERS)
        if not l then return false end
        i = i - l
        if i < 1 then return false end
        local b = byte(text, i)
        if b == 46 or b == 33 or b == 63 then return true end
    end
end

-- Is the gap between two tokens (bytes a..b) plain spaces on one line? A
-- full stop is allowed straight after an abbreviation ("St. Louis").
local function plain_gap(text, a, b, prev_text)
    if a > b then return true end
    local gap = sub(text, a, b)
    if ABBREVIATIONS[prev_text] and sub(gap, 1, 1) == "." then gap = sub(gap, 2) end
    return gap ~= "" and not gap:find("[^ \t\194\160]") and not gap:find("\194[^\160]")
end

function M.new(opts)
    local fold, lookup = opts.fold, opts.lookup
    -- Known first names (a table, or a function of a norm, so a caller's
    -- list can change after the matcher is made).
    local given = opts.given or {}
    local is_given = type(given) == "function" and given or function(n) return given[n] end
    local max_words = opts.max_words or 6
    local ignore = opts.ignore or {}
    local self = {}

    local function norm_of(str)
        return fold.fold(fold.strip_possessive(str))
    end

    -- Finds place names in text. Each match: { norm, text, start, stop, cue,
    -- the, in_name, single }: single, one word in the text (its norm may
    -- still have a space: "O'Brien" is `o brien`); cue, a place word just
    -- before it ("to Texas"); the,
    -- "the" just before it ("the Brazos"); in_name, a single word that is
    -- part of a longer capitalised name ("Pea Eye").
    -- Also returns info = { people = { norm = n }, lower = { word = true },
    -- pairs = { ["first\0second"] = n } }: evidence that capitalised words are
    -- people ("Lorena said", "Captain Allen"), the words seen in lowercase,
    -- and two-word names ("Pedro Flores"), so a scan that knows one half is a
    -- person can tell the other is too.
    -- step, if given, is called before each capitalised word is looked up
    -- (a long scan uses it to give the screen back now and then).
    function self:find(text, step)
        local tokens = tokenize(text)
        local nt = #tokens
        -- joined[k]: token k follows token k-1 across plain spaces only.
        local joined, lowered = {}, {}
        local lower_seen = {}
        for k = 1, nt do
            local t = tokens[k]
            lowered[k] = lower(t.text)
            if k > 1 then joined[k] = plain_gap(text, tokens[k - 1].e + 1, t.s - 1, tokens[k - 1].text) end
            if not t.cap and not all_caps(t.text) then lower_seen[norm_of(t.text)] = true end
        end
        local function name_part(k)
            local t = tokens[k]
            return t and t.cap and not STARTERS[lowered[k]] and not CUES[lowered[k]]
                and not lower_seen[norm_of(t.text)] and not TITLES[t.text]
        end

        -- Evidence of people: names next to PERSON_VERBS, after titles, and
        -- surnames after a given name.
        local people = {}
        local function person(k, n)
            local key = norm_of(tokens[k].text)
            if key ~= "" and not is_given(key) then people[key] = (people[key] or 0) + n end
        end
        for k = 1, nt do
            local t = tokens[k]
            if t.cap and not STARTERS[lowered[k]] then
                local nxt, prev = tokens[k + 1], tokens[k - 1]
                if nxt and joined[k + 1] and PERSON_VERBS[lowered[k + 1]] then
                    -- The whole name before the verb: "Pea Eye said".
                    local j = k
                    while j >= 1 and tokens[j].cap and not STARTERS[lowered[j]] do
                        person(j, 1)
                        if not joined[j] then break end
                        j = j - 1
                    end
                end
                if prev and joined[k] then
                    if PERSON_VERBS[lowered[k - 1]] then person(k, 1)
                    elseif lowered[k - 1] == "to" and tokens[k - 2] and joined[k - 1]
                        and PERSON_VERBS[lowered[k - 2]] then person(k, 1)
                    elseif prev.cap and is_given(norm_of(prev.text)) then person(k, 1) end
                end
                if prev and TITLES[prev.text] and (joined[k] or plain_gap(text, prev.e + 1, t.s - 1, "St")) then
                    person(k, 2)
                end
            end
        end

        local pairs_seen = {}
        for k = 2, nt do
            if joined[k] and name_part(k - 1) and name_part(k)
                and not (tokens[k + 1] and joined[k + 1] and name_part(k + 1))
                and not (k > 2 and joined[k - 1] and name_part(k - 2)) then
                local key = norm_of(tokens[k - 1].text) .. "\0" .. norm_of(tokens[k].text)
                pairs_seen[key] = (pairs_seen[key] or 0) + 1
            end
        end

        local sstart = {}
        -- Norms of single capitalised tokens seen mid-sentence anywhere in the text.
        local mid = {}
        for k = 1, nt do
            local t = tokens[k]
            if t.cap then
                sstart[k] = starts_sentence(text, t.s)
                if not sstart[k] then mid[norm_of(t.text)] = true end
            end
        end

        local out = {}
        local i = 1
        while i <= nt do
            local matched = false
            if tokens[i].cap then
                if step then step() end
                local top = math.min(max_words, nt - i + 1)
                -- Longest n-gram first; interior validity is monotonic, so find the cap.
                local valid_to = i
                for j = i + 1, i + top - 1 do
                    local t = tokens[j]
                    if joined[j] and (t.cap or CONNECTORS[t.text]) then valid_to = j else break end
                end
                for j = math.min(valid_to, i + top - 1), i, -1 do
                    if tokens[j].cap then
                        local first = i
                        if j > i and tokens[i].text == "The" then first = i + 1 end
                        if tokens[first].cap then
                            local a, b = tokens[first].s, tokens[j].e
                            local norm = norm_of(sub(text, a, b))
                            local ok
                            if first == j then
                                ok = #norm >= 3 and not ignore[norm]
                                    and not (first > 1 and TITLES[tokens[first - 1].text])
                                    and not (sstart[first] and not mid[norm])
                            else
                                ok = norm ~= "" and not ignore[norm]
                            end
                            if ok and not lookup(norm) then
                                -- "St John's" may be gazetteered as `st john s`.
                                local raw = fold.fold(sub(text, a, b))
                                if raw ~= norm and not ignore[raw] and lookup(raw) then norm = raw else ok = false end
                            end
                            if ok then
                                local before = first - 1
                                local cue = before >= 1 and joined[first] and CUES[lowered[before]] == true
                                if cue and lowered[before] == "to" and before > 1 and joined[before]
                                    and PERSON_VERBS[lowered[before - 1]] then
                                    cue = false
                                end
                                local in_name = false
                                if first == j then
                                    in_name = (joined[first] and name_part(first - 1))
                                        or (joined[j + 1] and name_part(j + 1)) or false
                                end
                                out[#out + 1] = { norm = norm, text = sub(text, a, b), start = a, stop = b,
                                    cue = cue, the = before >= 1 and joined[first] and lowered[before] == "the",
                                    in_name = in_name, single = first == j }
                                i = j + 1
                                matched = true
                                break
                            end
                        end
                    end
                end
            end
            if not matched then i = i + 1 end
        end
        return out, { people = people, lower = lower_seen, pairs = pairs_seen }
    end

    return self
end

local WS_QUOTES = {}
for _, c in ipairs({ " ", "\t", "\r", "\n", '"', "'", "(", ")", "[", "]",
    "\226\128\156", "\226\128\157", "\226\128\152", "\226\128\153", "\194\171", "\194\187" }) do
    WS_QUOTES[#WS_QUOTES + 1] = c
end

local function trim_set(s)
    local changed = true
    while changed do
        changed = false
        for _, c in ipairs(WS_QUOTES) do
            local l = #c
            while #s >= l and sub(s, 1, l) == c do s = sub(s, l + 1); changed = true end
            while #s >= l and sub(s, -l) == c do s = sub(s, 1, -l - 1); changed = true end
        end
    end
    return s
end

function M.clean_selection(s)
    local prev
    repeat
        prev = s
        s = trim_set(s)
        s = s:gsub("[%.,;:!%?]+$", "")
    until s == prev
    return require("whereabouts/fold").strip_possessive(s)
end

return M
