-- Base64 for pictures sent to Gemini. KOReader's LuaSocket mime.b64 when it is
-- there (fast, in C); otherwise this pure Lua 5.1 version.
local b64 = {}

local CHARS = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
local enc = {}
for i = 1, 64 do enc[i - 1] = CHARS:sub(i, i) end

local function pure(s)
    local out, n = {}, 0
    for i = 1, #s - 2, 3 do
        local a, b, c = s:byte(i, i + 2)
        local v = a * 65536 + b * 256 + c
        n = n + 1
        out[n] = enc[math.floor(v / 262144)] .. enc[math.floor(v / 4096) % 64]
            .. enc[math.floor(v / 64) % 64] .. enc[v % 64]
    end
    local rest = #s % 3
    if rest == 1 then
        local a = s:byte(#s)
        n = n + 1
        out[n] = enc[math.floor(a / 4)] .. enc[(a % 4) * 16] .. "=="
    elseif rest == 2 then
        local a, b = s:byte(#s - 1, #s)
        local v = a * 256 + b
        n = n + 1
        out[n] = enc[math.floor(v / 1024)] .. enc[math.floor(v / 16) % 64] .. enc[(v % 16) * 4] .. "="
    end
    return table.concat(out)
end

function b64.encode(s)
    local ok, mime = pcall(require, "mime")
    if ok and type(mime) == "table" and mime.b64 then
        local coded = mime.b64(s)
        if s == "" or coded then return coded or "" end
    end
    return pure(s)
end

return b64
