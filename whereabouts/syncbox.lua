-- What goes to the reader's other devices, and how it is locked. Pure Lua 5.1 but
-- for the hashes and the compressing, which are given in (deps: see new).
--
-- The code (12 letters and digits, 59 random bits) never leaves the devices. From
-- it come the name of the group, which the server gets, and two keys, which it does
-- not. A box is: 16 random bytes, the content (HMAC-SHA256 in counter mode), and an
-- HMAC over all of it and the item's name, checked before anything is opened.
local bit = require("bit")

local syncbox = {}

local LETTERS = "ABCDEFGHJKMNPQRSTUVWXYZ23456789" -- 31: no I, L, O, 0 or 1
local LENGTH, ROUNDS = 12, 2000
local MAGIC = "WAB1"
local MOST = 16 * 1024 * 1024 -- a box that says it is larger is not opened

-- Code ------------------------------------------------------------------------------

-- random(n): n random bytes. Bytes that would favour some letters are left out.
function syncbox.new_code(random)
    local out = {}
    while #out < LENGTH do
        for c in random(32):gmatch(".") do
            local n = c:byte()
            if n < 248 and #out < LENGTH then
                local i = n % #LETTERS + 1
                out[#out + 1] = LETTERS:sub(i, i)
            end
        end
    end
    return table.concat(out)
end

-- As typed (spaces, dashes, small letters) to a code, or nil when it cannot be one.
function syncbox.clean_code(text)
    local code = tostring(text or ""):upper():gsub("[%s%-]", "")
    if #code ~= LENGTH then return nil end
    for c in code:gmatch(".") do
        if not LETTERS:find(c, 1, true) then return nil end
    end
    return code
end

function syncbox.show_code(code) return (code:gsub("(....)(....)(....)", "%1-%2-%3")) end

-- Writing tables as text -----------------------------------------------------------

-- Keys in a fixed order, so that equal tables give equal text; numbers as exactly as
-- KOReader saves them, so that a saved table is still equal. Reading it back runs no
-- code, whatever was received.
local function write(v, out, depth)
    local kind = type(v)
    if depth > 40 then error("too deep") end
    if kind == "string" then out[#out + 1] = "s" .. #v .. ":" .. v
    elseif kind == "number" then out[#out + 1] = "n" .. (v == math.floor(v) and math.abs(v) < 1e15 and ("%d"):format(v) or ("%.14g"):format(v)) .. ";"
    elseif kind == "boolean" then out[#out + 1] = v and "t" or "f"
    elseif kind == "table" then
        local keys = {}
        for k in pairs(v) do keys[#keys + 1] = k end
        table.sort(keys, function(a, b)
            if type(a) ~= type(b) then return type(a) < type(b) end
            if type(a) == "boolean" then return a and not b end
            return a < b
        end)
        out[#out + 1] = "{"
        for _, k in ipairs(keys) do
            write(k, out, depth + 1)
            write(v[k], out, depth + 1)
        end
        out[#out + 1] = "}"
    else error("cannot write a " .. kind) end
end

function syncbox.write(v)
    local out = {}
    write(v, out, 0)
    return table.concat(out)
end

local function read(s, at, depth)
    local c = s:sub(at, at)
    if depth > 40 then error("too deep") end
    if c == "s" then
        local n, stop = s:match("^(%d+):()", at + 1)
        n = tonumber(n)
        if not n or stop + n - 1 > #s then error("cut short") end
        return s:sub(stop, stop + n - 1), stop + n
    elseif c == "n" then
        local n, stop = s:match("^([^;]+);()", at + 1)
        n = tonumber(n)
        if not n or n ~= n then error("not a number") end
        return n, stop
    elseif c == "t" then return true, at + 1
    elseif c == "f" then return false, at + 1
    elseif c == "{" then
        local t = {}
        at = at + 1
        while s:sub(at, at) ~= "}" do
            local k, v
            k, at = read(s, at, depth + 1)
            v, at = read(s, at, depth + 1)
            if type(k) == "table" then error("bad key") end
            t[k] = v
        end
        return t, at + 1
    end
    error("not understood")
end

-- The table, or nil when s is not one written by write.
function syncbox.read(s)
    local ok, v, at = pcall(read, s, 1, 0)
    if ok and at == #s + 1 then return v end
    return nil
end

-- A book without the book's text ---------------------------------------------------

local function each_quote(D, fn)
    for _, m in ipairs(D.mentions or {}) do fn(m, m.ch, m.quote_off or m.off) end
    for ch, list in pairs(type(D.ai) == "table" and D.ai.unresolved or {}) do
        for _, u in ipairs(list) do fn(u, ch, u.quote_off or u.off) end
    end
end

local function copy(t)
    if type(t) ~= "table" then return t end
    local out = {}
    for k, v in pairs(t) do out[k] = copy(v) end
    return out
end

-- D to send: each passage of the book is left out, and only its length and a
-- check of it kept (check(text): a few letters). What belongs to this device goes too.
function syncbox.pack_book(D, check)
    local out = copy(D)
    out.pack_version = nil
    -- partial: a long chapter not finished yet, with its passages.
    if type(out.ai) == "table" then out.ai.report, out.ai.partial = nil, nil end
    each_quote(out, function(m)
        if m.quote then m.quote_is, m.quote = { #m.quote, check(m.quote) }, nil end
    end)
    return out
end

-- What a book says: a table with nothing in it is as none at all. without: names of what
-- does not count.
local function text(D, without)
    local function some(t)
        if type(t) ~= "table" then return t end
        local out = {}
        for k, v in pairs(t) do if not (without and without[k]) then out[k] = some(v) end end
        return next(out) ~= nil and out or nil
    end
    return syncbox.write(some(D) or {})
end

-- Whether two books, as sent, say the same.
function syncbox.same(a, b) return text(a) == text(b) end

-- What a book says that others are told, sent or not. The passages are not in it: each
-- device finds them, and where they end, by itself.
local OWN = { quote = true, quote_is = true, quote_off = true, pack_version = true, report = true, partial = true }
function syncbox.gist(D) return text(D, OWN) end

local function evened(text) return (text:gsub("\194\160", " "):gsub("[ \t-\r]+", " ")) end

-- The passage of n letters that ends at stop, or nil. Scans of earlier versions end it a
-- little late, after a quotation mark or a space.
local function ends_at(text, stop, n, is_it)
    local near = evened(text:sub(math.max(1, stop - 3 * n - 40), stop))
    for late = 0, 8 do
        local quote = near:sub(-n - late, -1 - late)
        if #quote == n and is_it(quote) then return quote end
    end
end

-- The passage of n letters that names name after all, there where the name ends at stop or
-- further on in text, and where it ends itself. Scans up to 2.6.0 did not always keep that.
local function goes_on(text, stop, n, name, is_it)
    local from = 1
    while stop do
        for at = math.max(from, stop - n - 40), stop do
            if not text:sub(at - 1, at - 1):find("^%w") or text:byte(at) >= 192 then
                local quote, ends = "", at - 1
                while #quote < n and ends < #text do
                    ends = ends + n - #quote
                    quote = evened(text:sub(at, ends))
                end
                if #quote == n and is_it(quote) then return quote, ends end
            end
        end
        from = stop + 1
        stop = type(name) == "string" and name ~= "" and select(2, text:find(name, from, true))
    end
end

-- Puts the passages back from the book on this device. text(ch): chapter ch. One
-- that is not found stays marked, for a device that has it. rest: as in deps, below.
function syncbox.unpack_book(D, text, check, rest)
    local texts = {}
    each_quote(D, function(m, ch, stop)
        local is = m.quote_is
        if type(is) ~= "table" or type(is[1]) ~= "number" or type(stop) ~= "number" then return end
        if rest then rest() end
        if texts[ch] == nil then texts[ch] = text(ch) or "" end
        local n, is_it = is[1], function(quote) return check(quote) == is[2] end
        local quote, ends = ends_at(texts[ch], stop, n, is_it), nil
        if not quote and not m.quote_off then quote, ends = goes_on(texts[ch], stop, n, m.text or m.name, is_it) end
        if not quote then return end
        m.quote, m.quote_is = quote, nil
        if ends and ends > stop then m.quote_off = ends end
    end)
    return D
end

-- Notes where the passages end that go on after the name, or are further on in the
-- chapter: until then they are not to be shown. Returns how many were not noted yet.
function syncbox.note_ends(D, text, rest)
    local texts, n = {}, 0
    each_quote(D, function(m, ch, stop)
        if type(m.quote) ~= "string" or m.quote == "" or m.quote_off or type(stop) ~= "number" then return end
        if rest then rest() end
        if texts[ch] == nil then texts[ch] = text(ch) or "" end
        local function is_it(quote) return quote == m.quote end
        if ends_at(texts[ch], stop, #m.quote, is_it) then return end
        local quote, ends = goes_on(texts[ch], stop, #m.quote, m.text or m.name, is_it)
        if quote and ends > stop then m.quote_off, n = ends, n + 1 end
    end)
    return n
end

-- How many passages of D are only marked.
function syncbox.missing(D)
    local n = 0
    each_quote(D, function(m) if m.quote_is then n = n + 1 end end)
    return n
end

-- Keys and boxes ---------------------------------------------------------------------

-- deps: hmac(key, message) -> 32 bytes, zip(s), unzip(s, length), random(n); rest(), if
-- there, is called often during long work
function syncbox.keys(code, deps)
    local u = deps.hmac(code, "whereabouts sync 1\0\0\0\1")
    local sum = { u:byte(1, 32) }
    for _ = 2, ROUNDS do
        u = deps.hmac(code, u)
        for i = 1, 32 do sum[i] = bit.bxor(sum[i], u:byte(i)) end
    end
    local main = string.char(unpack(sum))
    return { group = deps.hmac(main, "group"), lock = deps.hmac(main, "lock"), seal = deps.hmac(main, "seal"),
        name = deps.hmac(main, "name") }
end

function syncbox.hex(s) return (s:gsub(".", function(c) return ("%02x"):format(c:byte()) end)) end

-- What the server knows an item (a book) as.
function syncbox.item(keys, id, deps) return syncbox.hex(deps.hmac(keys.name, id)) end

local function scramble(key, nonce, s, deps)
    local out = {}
    for at = 1, #s, 32 do
        if deps.rest then deps.rest() end
        local pad, piece = deps.hmac(key, nonce .. ("%012d"):format(at)), s:sub(at, at + 31)
        local bytes = { piece:byte(1, #piece) }
        for i = 1, #bytes do bytes[i] = bit.bxor(bytes[i], pad:byte(i)) end
        out[#out + 1] = string.char(unpack(bytes))
    end
    return table.concat(out)
end

function syncbox.lock(keys, item, v, deps)
    local plain = syncbox.write(v)
    local nonce = deps.random(16)
    local head = MAGIC .. nonce .. scramble(keys.lock, nonce, ("%010d"):format(#plain) .. deps.zip(plain), deps)
    return head .. deps.hmac(keys.seal, item .. head)
end

-- The content of a box, or nil: not made with this code, for another item, or damaged.
function syncbox.open(keys, item, box, deps)
    if type(box) ~= "string" or #box < 4 + 16 + 10 + 32 or box:sub(1, 4) ~= MAGIC then return nil end
    local head, seal = box:sub(1, -33), box:sub(-32)
    local right, diff = deps.hmac(keys.seal, item .. head), 0
    for i = 1, 32 do diff = bit.bor(diff, bit.bxor(right:byte(i), seal:byte(i))) end
    if diff ~= 0 then return nil end
    local plain = scramble(keys.lock, head:sub(5, 20), head:sub(21), deps)
    local size = tonumber(plain:sub(1, 10))
    if not size or size > MOST then return nil end
    local ok, text = pcall(deps.unzip, plain:sub(11), size)
    return ok and type(text) == "string" and #text == size and syncbox.read(text) or nil
end

return syncbox
