-- Name folding, the Lua twin of mappack/namefold.py (rule
-- "nfkd-strip-extramap-lower-alnum-v1"). Pure Lua 5.1 arithmetic: no ffi, bit or jit.
local M = {}

local byte, char = string.byte, string.char

-- Decode the UTF-8 sequence starting at byte i of s.
-- Returns codepoint, next index; or nil, i + 1 for an invalid byte.
local function decode(s, i)
    local b1 = byte(s, i)
    if b1 < 0x80 then return b1, i + 1 end
    local n, cp, lo, hi
    if b1 >= 0xC2 and b1 <= 0xDF then
        n, cp = 1, b1 - 0xC0
    elseif b1 >= 0xE0 and b1 <= 0xEF then
        n, cp = 2, b1 - 0xE0
    elseif b1 >= 0xF0 and b1 <= 0xF4 then
        n, cp = 3, b1 - 0xF0
    else
        return nil, i + 1
    end
    -- Allowed range of the second byte rules out overlong forms, surrogates, > U+10FFFF.
    lo, hi = 0x80, 0xBF
    if b1 == 0xE0 then lo = 0xA0
    elseif b1 == 0xED then hi = 0x9F
    elseif b1 == 0xF0 then lo = 0x90
    elseif b1 == 0xF4 then hi = 0x8F end
    for k = 1, n do
        local b = byte(s, i + k)
        if not b or b < (k == 1 and lo or 0x80) or b > (k == 1 and hi or 0xBF) then
            return nil, i + 1
        end
        cp = cp * 64 + (b - 0x80)
    end
    return cp, i + n + 1
end

-- Letters of other scripts. Those written without spaces between words are kept
-- apart, so that a name in them is a run of words like any other.
local SPACED = { { 0x370, 0x3FF }, { 0x400, 0x52F }, { 0x531, 0x587 }, { 0x5D0, 0x5EA }, { 0x620, 0x64A }, { 0x671, 0x6D3 },
    { 0x900, 0xDFF }, { 0x10A0, 0x10FF }, { 0x1200, 0x137F } }
local UNSPACED = { { 0xE00, 0xEFF }, { 0x1000, 0x109F }, { 0x1780, 0x17FF }, { 0x3041, 0x30FF }, { 0x3400, 0x9FFF }, { 0xAC00, 0xD7A3 } }
local ACCENTED = { [0x386] = 0x3B1, [0x388] = 0x3B5, [0x389] = 0x3B7, [0x38A] = 0x3B9, [0x38C] = 0x3BF, [0x38E] = 0x3C5,
    [0x38F] = 0x3C9, [0x390] = 0x3B9, [0x3AC] = 0x3B1, [0x3AD] = 0x3B5, [0x3AE] = 0x3B7, [0x3AF] = 0x3B9, [0x3C2] = 0x3C3,
    [0x3CA] = 0x3B9, [0x3CC] = 0x3BF, [0x3CD] = 0x3C5, [0x3CE] = 0x3C9, [0x451] = 0x435 }

local function within(cp, ranges)
    for _, r in ipairs(ranges) do if cp >= r[1] and cp <= r[2] then return true end end
    return false
end

local function encode(cp)
    if cp < 0x800 then return char(0xC0 + math.floor(cp / 64), 0x80 + cp % 64) end
    return char(0xE0 + math.floor(cp / 4096), 0x80 + math.floor(cp / 64) % 64, 0x80 + cp % 64)
end

-- A character the pack's rule drops, for names it has none of ("Москва").
local function other_script(cp)
    if cp < 0x370 or cp > 0xD7A3 then return " " end
    if cp >= 0x391 and cp <= 0x3AB or cp >= 0x410 and cp <= 0x42F then cp = cp + 32
    elseif cp >= 0x400 and cp <= 0x40F then cp = cp + 80
    elseif cp >= 0x460 and cp <= 0x52F and cp % 2 == 0 and not (cp >= 0x482 and cp <= 0x489) then cp = cp + 1 end
    cp = ACCENTED[cp] or cp
    if within(cp, SPACED) then return encode(cp) end
    if within(cp, UNSPACED) then return " " .. encode(cp) .. " " end
    return " "
end

-- wide: also keeps the letters of other scripts.
local function make_fold(tbl, wide)
    local dropped = wide and "[%z\1-\47\58-\96\123-\127]+" or "[^a-z0-9]+"
    return function(s)
        local out, n, i, len = {}, 0, 1, #s
        while i <= len do
            local cp, nxt = decode(s, i)
            local piece
            if cp == nil then
                piece = " "
            elseif cp < 0x80 then
                if cp >= 65 and cp <= 90 then cp = cp + 32 end
                piece = char(cp)
            else
                piece = tbl[cp] or wide and other_script(cp) or " "
            end
            n = n + 1
            out[n] = piece
            i = nxt
        end
        local folded = table.concat(out):gsub(dropped, " ")
        return (folded:gsub("^ ", ""):gsub(" $", ""))
    end
end

-- Remove a trailing 's or ' (ASCII or typographic apostrophe: ’s and ’).
function M.strip_possessive(s)
    local t = s:gsub("'s$", ""):gsub("\226\128\153s$", "")
    if t == s then t = s:gsub("'$", ""):gsub("\226\128\153$", "") end
    return t
end

-- Load a pack's fold_table.lua; returns { fold = function(s), strip_possessive = ...,
-- strict = the pack's own rule }. fold is the same for every name the pack can have.
function M.load(path)
    local chunk, err = loadfile(path)
    if not chunk then error("cannot load fold table: " .. tostring(err), 2) end
    setfenv(chunk, {})
    local ok, tbl = pcall(chunk)
    if not ok or type(tbl) ~= "table" then
        error("fold table did not return a table: " .. tostring(tbl), 2)
    end
    return {
        fold = make_fold(tbl, true),
        strict = make_fold(tbl),
        strip_possessive = M.strip_possessive,
    }
end

return M
