-- Turns Gemini's reply into checked records. Nothing in a reply is trusted:
-- a field of the wrong kind counts as missing. Whether a record is supported
-- by the text is checked later (ai_apply). Pure Lua 5.1.
local json = require("json")

local ai_parse = {}

ai_parse.MAX_QUOTE = 160 -- characters
ai_parse.MAX_NAME = 80
ai_parse.MAX_CONTEXT = 120
ai_parse.MAX_RECORDS = 600

ai_parse.BAD_REPLY = "Gemini's reply was not in the expected format. Nothing from it was used."

local TYPES = { town = true, region = true, country = true, river = true, lake = true, mountain = true,
    island = true, site = true, other = true }
local VERDICTS = { accept = true, reject = true, unresolved = true }
local WORLDS = { real = true, real_invented = true, invented = true }
local GENRES = { history = true, fiction = true }

-- A string, on one line, trimmed and at most max characters (never cut
-- inside one, nor, with whole, inside a word); nil when it is not a string or is empty.
local function text_of(v, max, whole)
    if type(v) ~= "string" then return nil end
    v = v:gsub("[%z\1-\32\127]+", " "):gsub("^ ", ""):gsub(" $", "")
    if v == "" or v:lower() == "null" then return nil end
    local chars = 0
    for i = 1, #v do
        local b = v:byte(i)
        if b < 128 or b > 191 then
            chars = chars + 1
            if chars > max then
                local cut = v:sub(1, i - 1)
                if whole and b ~= 32 then cut = cut:match("^(.+) [^ ]*$") or cut end
                return (cut:gsub(" $", ""))
            end
        end
    end
    return v
end

local function position(lat, lon)
    if type(lat) ~= "number" or type(lon) ~= "number" then return nil end
    -- Written so that NaN fails too. 0, 0 is a filled-in blank.
    if not (lat >= -90 and lat <= 90 and lon >= -180 and lon <= 180) or (lat == 0 and lon == 0) then
        return nil
    end
    return lat, lon
end

-- Where each record of a reply starts: a brace and any key but the outer ones.
local RECORD = '{[ \t\r\n]*"([%a_]+)"[ \t\r\n]*:'
local OUTER = { book = true, places = true, setting = true, period = true, world = true, genre = true }

-- One record on its own. Gemini often forgets to escape the quotation marks
-- of dialogue inside a passage: then those are escaped first.
local function decode_record(s)
    local ok, r = pcall(json.decode, s)
    if ok and type(r) == "table" then return r end
    s = s:gsub(':([ \t]*)%+(%d)', ":%1%2")
    -- {"ch":99,name":"Ogallala"}
    s = s:gsub('([,{][ \t\r\n]*)([%a_]+"[ \t]*:)', '%1"%2')
    ok, r = pcall(json.decode, s)
    if ok and type(r) == "table" then return r end
    local a, b = s:find('"quote"[ \t\r\n]*:[ \t\r\n]*"')
    local stop = b and (s:find('"[ \t\r\n]*,[ \t\r\n]*"[%a_]+"[ \t\r\n]*:', b + 1) or s:find('"[ \t\r\n]*}[ \t\r\n]*$', b + 1))
    if a and stop then
        local passage = s:sub(b + 1, stop - 1):gsub('\\"', '"'):gsub('"', '\\"')
        s = s:sub(1, b) .. passage .. s:sub(stop)
    end
    ok, r = pcall(json.decode, s)
    return ok and type(r) == "table" and r or nil
end

-- The records of a reply, read one by one: KOReader's JSON reader refuses a
-- reply with one slip in it, and, worse, quietly drops entries when a comma is
-- missing or there is one block for each chapter. Returns the records, how
-- many could not be read, whether the reply breaks off (the last record, which
-- may be half a one, is then not among them), and that record's chapter.
local function each_record(text)
    local starts = {}
    local from, _, key = text:find(RECORD)
    while from do
        local start, outer = from, OUTER[key]
        from, _, key = text:find(RECORD, from + 1)
        -- Anything without a chapter belongs to the record before it.
        if not outer and text:sub(start, (from or #text + 1) - 1):find('"ch"[ \t\r\n]*:') then starts[#starts + 1] = start end
    end
    local out, broken = {}, 0
    for i, at in ipairs(starts) do
        local span = text:sub(at, (starts[i + 1] or #text + 1) - 1)
        -- Its end is the last brace before the next record, or before the
        -- end of the list.
        local body, tail = span:match("^(.-})([ \t\r\n]*,?[ \t\r\n]*%].*)$")
        if i < #starts and not body then body = span:match("^(.*})") end
        if i == #starts and not tail then
            return out, broken, true, tonumber(span:match('"ch"[ \t\r\n]*:[ \t\r\n]*(%d+)[^%d]'))
        end
        local r = body and (decode_record(body) or decode_record(body:match("^.-}")))
        if r then out[#out + 1] = r else broken = broken + 1 end
    end
    return out, broken, false
end

-- The chapters a reply that breaks off has finished with: Gemini goes through
-- them in order, so those before the last one it names. None when it did not.
-- half: the chapter of the record it breaks off in.
local function finished(records, chapters, half)
    local out, last = {}, nil
    for _, r in ipairs(records) do
        local ch = tonumber(r.ch)
        if not ch or not chapters[ch] or (last and ch < last) then return {} end
        if last and ch > last then out[last] = true end
        last = ch
    end
    if last and half and chapters[half] and half > last then out[last] = true end
    return out
end

-- The shape of a reply that could not be read, for the log: its letters and
-- digits are masked, so that none of the book's text is written down.
function ai_parse.shape(text)
    if type(text) ~= "string" then return type(text) end
    local function mask(s) return (s:gsub("[%a\128-\255]+", "x"):gsub("%d+", "0"):gsub("[%c ]+", " ")) end
    return #text .. " bytes: " .. mask(text:sub(1, 300)) .. " ... " .. mask(text:sub(-200))
end

-- text: the reply. sent: { options = { [id] = ... }, chapters = { [ch] = true } },
-- what the request offered. Returns { book = { setting, period }, records,
-- dropped (entries with no name, or for a chapter that was not sent) },
-- or nil, a message for the reader, and whether the reply breaks off.
-- cut: Google says the reply was cut short. A reply cut short, or one that
-- breaks off, gives only the chapters it had finished, as finished = { [ch] = true }
-- (none of them when it was about one chapter: see ai_apply.covers).
function ai_parse.parse(text, sent, cut)
    local from = type(text) == "string" and text:find("{", 1, true)
    local to = from and text:match("^.*()}")
    local ok, reply
    if to then ok, reply = pcall(json.decode, text:sub(from, to)) end
    local whole = ok and type(reply) == "table" and type(reply.places) == "table"
        and (next(reply.places) == nil or reply.places[1] ~= nil)
    local records, broken, ends, half = nil, 0, false, nil
    if type(text) == "string" then records, broken, ends, half = each_record(text) end
    cut = cut or (ends and not whole)
    -- One or two bad records are left out; more, and the reply is no use.
    if records and broken > math.max(2, (#records + broken) / 10) then records = nil end
    local only, n = nil, 0
    for ch in pairs(sent.chapters) do only, n = ch, n + 1 end
    if cut then
        if not records or not records[1] or (n > 1 and not next(finished(records, sent.chapters, half))) then return nil, ai_parse.BAD_REPLY, true end
    elseif whole and (not records or #records + broken <= #reply.places) then
        records, broken = reply.places, 0
    elseif not records or not (records[1] or whole) then
        return nil, ai_parse.BAD_REPLY, false
    end
    if type(reply) ~= "table" then reply = {} end
    local out = { book = {}, records = {}, dropped = broken, finished = cut and finished(records, sent.chapters, half) or nil }
    if type(reply.book) == "table" then
        out.book.setting = text_of(reply.book.setting, ai_parse.MAX_CONTEXT)
        out.book.period = text_of(reply.book.period, ai_parse.MAX_CONTEXT)
        if WORLDS[reply.book.world] then out.book.world = reply.book.world end
        if GENRES[reply.book.genre] then out.book.genre = reply.book.genre end
    end
    for _, r in ipairs(records) do
        if #out.records >= ai_parse.MAX_RECORDS then break end
        if type(r) == "table" then
            local ch = tonumber(r.ch)
            -- With one chapter sent there is no doubt which is meant.
            if n == 1 then ch = only end
            local name = text_of(r.name, ai_parse.MAX_NAME)
            if name and ch and sent.chapters[ch] then
                local lat, lon = position(r.lat, r.lon)
                local country = text_of(r.country, 10)
                out.records[#out.records + 1] = {
                    ch = ch, name = name,
                    type = TYPES[r.type] and r.type or nil,
                    verdict = VERDICTS[r.verdict] and r.verdict or "unresolved",
                    quote = text_of(r.quote, ai_parse.MAX_QUOTE, true),
                    pick = type(r.pick) == "string" and sent.options[r.pick] and r.pick or nil,
                    modern_name = text_of(r.modern_name, ai_parse.MAX_NAME),
                    country = country and country:match("^%a%a$") and country:upper() or nil,
                    lat = lat, lon = lon,
                    fictional = r.fictional == true,
                    anchor = text_of(r.anchor, ai_parse.MAX_NAME),
                }
            else
                out.dropped = out.dropped + 1
            end
        end
    end
    return out
end

return ai_parse
