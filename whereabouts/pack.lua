-- Opens the offline map pack (pack.lua, fold_table.lua, places.sqlite, tiles.mbtiles).
local fold = require("whereabouts/fold")
local sqldb = require("whereabouts/sqldb")

local M = {}

M.FORMAT = 2
M.FOLD_RULE = "nfkd-strip-extramap-lower-alnum-v1"

M.MESSAGES = {
    missing = "Whereabouts needs its world map.",
    incompatible = "This map is damaged, or does not go with this version of Whereabouts. It can be downloaded again under Settings.",
}

local function exists(path)
    local f = io.open(path, "rb")
    if f then f:close() return true end
    return false
end

local Pack = {}
Pack.__index = Pack

function Pack:close()
    if self.places_db then self.places_db:close() self.places_db = nil end
    if self.tiles_db then self.tiles_db:close() self.tiles_db = nil end
end

-- What pack.lua says about the map, or nil.
local function manifest_of(path)
    local chunk = loadfile(path)
    if not chunk then return nil end
    setfenv(chunk, {})
    local ok, manifest = pcall(chunk)
    return ok and type(manifest) == "table" and manifest or nil
end

-- The version of the map in dir, or nil when there is none.
function M.version(dir)
    local manifest = manifest_of(dir .. "/pack.lua")
    return manifest and tostring(manifest.version) or nil
end

-- Size in bytes of a file, or nil.
local function size_of(path)
    local f = io.open(path, "rb")
    if not f then return nil end
    local n = f:seek("end")
    f:close()
    return n
end

local function megabytes(n) return string.format("%.0f MB", n / 1000000) end

-- The first file of dir whose size is not that in sizes ({ [name] = bytes }), in
-- plain words, or nil.
function M.wrong_size(dir, sizes)
    local names = {}
    for name in pairs(sizes or {}) do names[#names + 1] = name end
    table.sort(names)
    for _, name in ipairs(names) do
        local have, want = size_of(dir .. "/" .. name), sizes[name]
        if have and have ~= want then
            if want >= 1000000 then
                return string.format("%s is %s, but should be %s: it was not copied whole.", name, megabytes(have), megabytes(want))
            end
            return string.format("%s is %d bytes, but should be %d: it was not copied whole.", name, have, want)
        end
    end
end

-- nil, "missing" or "incompatible", and for incompatible what failed, in plain words.
function M.open(dir)
    local files = {}
    for _, name in ipairs({ "pack.lua", "fold_table.lua", "places.sqlite", "tiles.mbtiles" }) do
        files[name] = dir .. "/" .. name
        if not exists(files[name]) then return nil, "missing" end
    end

    local manifest = manifest_of(files["pack.lua"])
    if not manifest then return nil, "incompatible", "pack.lua could not be read." end
    if manifest.format ~= M.FORMAT or manifest.fold_rule ~= M.FOLD_RULE then
        return nil, "incompatible", "The map is version " .. tostring(manifest.version) .. ", which does not go with this version of Whereabouts."
    end

    local fold_ok, F = pcall(fold.load, files["fold_table.lua"])
    if not fold_ok then return nil, "incompatible", "fold_table.lua could not be read. (" .. tostring(F) .. ")" end

    local places_db, perr = sqldb.open(files["places.sqlite"])
    if not places_db then return nil, "incompatible", "places.sqlite could not be opened. (" .. tostring(perr) .. ")" end
    local tiles_db, terr = sqldb.open(files["tiles.mbtiles"])
    if not tiles_db then
        places_db:close()
        return nil, "incompatible", "tiles.mbtiles could not be opened. (" .. tostring(terr) .. ")"
    end

    return setmetatable({
        manifest = manifest,
        dir = dir,
        fold = F,
        places_db = places_db,
        tiles_db = tiles_db,
    }, Pack)
end

return M
