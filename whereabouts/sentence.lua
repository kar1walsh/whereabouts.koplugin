-- The whole sentence of the book round the few words Gemini quoted, for the place card.
-- Pure Lua 5.1.
local evidence = require("whereabouts/evidence")

local sentence = {}

sentence.MAX = 240 -- characters; a longer one is cut at whole words

local OPEN, CLOSE, ELLIPSIS = "\226\128\156", "\226\128\157", "\226\128\166" -- “ ” …
local SINGLE_OPEN, SINGLE_CLOSE = "\226\128\152", "\226\128\153" -- ‘ ’

-- A full stop after one of these ends no sentence.
local ABBREVIATED = {}
for w in ("mr mrs ms dr st ste mt ft messrs mme mlle prof rev hon gen col maj capt cpt lt sgt cpl gov sen rep pres jr sr vs"):gmatch("%a+") do
    ABBREVIATED[w] = true
end
-- Nor after one of these before a number.
local BEFORE_NUMBER = { no = true, nos = true, vol = true, p = true, pp = true, fig = true, ch = true }

local function evened(s) return (s:gsub("\194\160", " "):gsub("%s+", " ")) end
local function trimmed(s) return (s:gsub("^ ", ""):gsub(" $", "")) end
local function length(s) return select(2, s:gsub("[%z\1-\127\194-\244]", "")) end

-- The byte after the full stops, or after the closing marks, that begin at i.
local function past(text, i, marks)
    while true do
        local three = text:sub(i, i + 2)
        if marks[three] then i = i + 3
        elseif marks[text:sub(i, i)] then i = i + 1
        else return i end
    end
end
local STOPS = { ["."] = true, ["!"] = true, ["?"] = true, [ELLIPSIS] = true }
local CLOSING = { ['"'] = true, ["'"] = true, [")"] = true, ["]"] = true, [CLOSE] = true, [SINGLE_CLOSE] = true }

-- Where the sentence going on at i ends in text, which is one paragraph.
local function end_of(text, i)
    while true do
        local at = text:find("[%.!%?\226]", i)
        if not at then return #text end
        local after = past(text, at, STOPS)
        if after == at then
            i = at + 1 -- another mark that begins with the same byte
        else
            local stop = past(text, after, CLOSING)
            local next_one = text:match("^[ \t\r\194\160]+(.)", stop)
            if stop > #text then return #text end
            local goes_on = not next_one or next_one:find("%l")
            if not goes_on and text:sub(at, after - 1) == "." then
                local word = text:sub(math.max(1, at - 12), at - 1):match("[%a\128-\255]+$") or ""
                goes_on = ABBREVIATED[word:lower()] or word:find("^%u$") and word ~= "I"
                    or BEFORE_NUMBER[word:lower()] and next_one:find("%d")
            end
            if not goes_on then return stop - 1 end
            i = stop
        end
    end
end

-- Double marks inside become single ones, as the card puts double ones round it all.
-- A mark whose other half is in another sentence goes, or gets its half back.
local function single_marks(s)
    local open, i = {}, 1
    local first, final = false, false
    while true do
        local at = s:find("\226\128[\156\157]", i)
        if not at then break end
        if s:sub(at, at + 2) == OPEN then open[#open + 1] = at
        elseif open[1] then open[#open] = nil
        elseif at + 2 == #s then final = true
        else first = true end
        i = at + 3
    end
    if final then s = s:sub(1, -4) end
    if open[1] == 1 then s = s:sub(4)
    elseif open[1] then s = s .. CLOSE end
    if first then s = OPEN .. s end
    if select(2, s:gsub('"', "")) % 2 == 1 then
        if s:sub(1, 1) == '"' then s = s:sub(2) elseif s:sub(-1) == '"' then s = s:sub(1, -2) end
    end
    return (s:gsub(OPEN, SINGLE_OPEN):gsub(CLOSE, SINGLE_CLOSE):gsub('"', "'"))
end

-- The first (or, from_end, the last) n characters of s, less the word that is cut through.
local function some(s, n, from_end)
    if length(s) <= n then return s end
    local ends = {}
    for at in s:gmatch("()[%z\1-\127\194-\244]") do ends[#ends + 1] = at end
    if from_end then
        if n < 1 then return ELLIPSIS end
        local part = s:sub(ends[#ends - n + 1])
        return ELLIPSIS .. (part:match("^%S* (.*)$") or part)
    end
    local part = n < 1 and "" or s:sub(1, ends[n + 1] - 1)
    return ((part:match("^(.*) ") or part):gsub("[%s,;:]+$", "")) .. ELLIPSIS
end

-- The sentence of text round quote, whose last byte is at stop (or a few before it), on
-- one line; nil when the quote is not there, or when the sentence goes on past limit,
-- the last byte the reader may see. max: characters.
function sentence.around(text, quote, stop, max, limit)
    if type(text) ~= "string" or type(quote) ~= "string" or type(stop) ~= "number" or stop < 1 or stop > #text then return nil end
    max = max or sentence.MAX
    local start = math.max(1, stop - 3 * #quote - 40)
    local near = text:sub(start, stop)
    local found, to, from = evidence.find(near, quote)
    -- Scans of earlier versions end it a little late (see syncbox).
    if not found or #near - to > 8 then return nil end
    from, to = start + from - 1, start + to - 1
    -- The paragraph, then the sentences in it.
    local first = from
    while first > 1 and text:byte(first - 1) ~= 10 do first = first - 1 end
    local last = (text:find("\n", to, true) or #text + 1) - 1
    local paragraph = text:sub(first, last)
    from, to = from - first + 1, to - first + 1
    local a, b = 1, end_of(paragraph, 1)
    while b < from do a, b = b + 1, end_of(paragraph, b + 1) end
    while b < to do b = end_of(paragraph, b + 1) end
    if limit and first + b - 1 > limit then return nil end
    local before, after = evened(paragraph:sub(a, from - 1)):gsub("^ ", ""), evened(paragraph:sub(to + 1, b)):gsub(" $", "")
    local room = max - length(found)
    if length(before) + length(after) > room then
        local share = math.max(math.floor(room / 2), room - length(after))
        before = some(before, share, true)
        after = some(after, room - math.min(share, length(before)))
    end
    return single_marks(trimmed(before .. found .. after))
end

return sentence
