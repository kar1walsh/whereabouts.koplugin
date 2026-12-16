-- Finds a passage Gemini quoted in the text it was sent. Pure Lua 5.1.
local evidence = {}

-- Gemini copies words faithfully but often changes spacing, quotation marks,
-- dashes and dots. Each such run matches any run of the same sort. (Byte
-- classes: they also cover the UTF-8 bytes of the curly and long forms.)
-- Not %s: in some locales it matches a byte inside an accented letter.
local SPACE = "[ \t-\r\194\160]+"
local MARKS = "['\"\226\128\152\153\156\157]+"
local DASH = "[%-\226\128\144-\149]+"
local DOTS = "[%.\226\128\166]+"
local CLASS = { [" "] = SPACE, ["\t"] = SPACE, ["\n"] = SPACE, ["\r"] = SPACE, ["\194\160"] = SPACE,
    ["'"] = MARKS, ['"'] = MARKS, ["\226\128\152"] = MARKS, ["\226\128\153"] = MARKS,
    ["\226\128\156"] = MARKS, ["\226\128\157"] = MARKS,
    ["-"] = DASH, ["\226\128\144"] = DASH, ["\226\128\145"] = DASH, ["\226\128\146"] = DASH,
    ["\226\128\147"] = DASH, ["\226\128\148"] = DASH, ["\226\128\149"] = DASH,
    ["."] = DOTS, ["\226\128\166"] = DOTS }

local function pattern_of(quote)
    local parts = {}
    for c in quote:gmatch("[%z\1-\127\194-\244][\128-\191]*") do
        local class = CLASS[c]
        if not class then
            parts[#parts + 1] = c:gsub("^%p$", "%%%0")
        elseif parts[#parts] ~= class then
            parts[#parts + 1] = class
        end
    end
    -- Marks and dots Gemini put round the passage are not part of it.
    -- (Ending on a plain character also means a match never ends inside one.)
    local function loose(p) return p == SPACE or p == MARKS or p == DOTS or p == DASH end
    while loose(parts[1]) do table.remove(parts, 1) end
    while loose(parts[#parts]) do parts[#parts] = nil end
    return table.concat(parts)
end

-- True when the character ending at (last) or starting at byte i is part of a
-- word. Punctuation outside ASCII (U+0080-00BF, U+2000-2FFF) is not.
local function word_at(text, i, last)
    if last then
        while i > 1 and text:byte(i) >= 128 and text:byte(i) < 192 do i = i - 1 end
    end
    local b = text:byte(i)
    if not b then return false end
    return (b >= 48 and b <= 57) or (b >= 65 and b <= 90) or (b >= 97 and b <= 122) or (b >= 195 and b <= 223)
end

-- "rode to Bangor" is not in "rode to Bangorville".
local function whole_words(text, s, e)
    return not (s > 1 and word_at(text, s) and word_at(text, s - 1, true))
        and not (word_at(text, e, true) and word_at(text, e + 1))
end

-- Plain letters only, so that every byte keeps its position.
function evidence.lower(s) return (s:gsub("[A-Z]+", string.lower)) end
function evidence.upper(s) return (s:gsub("[a-z]+", string.upper)) end

-- The passage as the text has it (spacing evened out), the number of bytes of
-- text up to its end, and where it starts; nil when the text does not contain it. A passage
-- found more than once counts as its last copy, so the spoiler guard never
-- shows it too early. any_case: capitals make no difference ("THE ROAD TO BANGOR").
function evidence.find(text, quote, any_case)
    local written = text
    if any_case then text, quote = evidence.lower(text), evidence.lower(quote) end
    local pattern = pattern_of(quote)
    if pattern == "" then return nil end
    local s, e
    local from, to = text:find(pattern)
    while from do
        if whole_words(text, from, to) then s, e = from, to end
        from, to = text:find(pattern, from + 1)
    end
    if not s then return nil end
    return (written:sub(s, e):gsub("\194\160", " "):gsub("[ \t-\r]+", " ")), e, s
end

return evidence
