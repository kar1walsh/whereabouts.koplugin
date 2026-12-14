-- Thin read-only SQLite wrapper over KOReader's lua-ljsqlite3.
-- Interface: sqldb.open(path) -> db | nil, err; db:rows(sql, ...) -> { {col=value}, ... }; db:close().
-- BLOBs come back as Lua byte strings.
-- Specs replace this module with a Python-sqlite stand-in (LuaJIT's ffi is unavailable there).
local ffi = require("ffi")
local SQ3 = require("lua-ljsqlite3/init")

local M = {}
local Db = {}
Db.__index = Db

function M.open(path)
    local ok, conn = pcall(SQ3.open, path, "ro")
    if not ok then return nil, tostring(conn) end
    return setmetatable({ conn = conn }, Db)
end

function Db:rows(sql, ...)
    local stmt = self.conn:prepare(sql)
    local ok, result = pcall(function(...)
        stmt:bind(...)
        local out, header = {}, {}
        while true do
            local row = stmt:step({}, header)
            if not row then break end
            local rec = {}
            for i = 1, #header do
                local v = row[i]
                -- INTEGER columns arrive as int64 cdata; make them plain numbers.
                if type(v) == "cdata" then v = tonumber(v)
                -- BLOB columns arrive as { ptr, size }, valid only until the next step: copy them.
                elseif type(v) == "table" then v = ffi.string(v[1], v[2]) end
                rec[header[i]] = v
            end
            out[#out + 1] = rec
        end
        return out
    end, ...)
    stmt:close()
    if not ok then error(result, 0) end
    return result
end

function Db:close()
    if self.conn then
        self.conn:close()
        self.conn = nil
    end
end

return M
