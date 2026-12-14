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

function M.open(dir)
    local files = {}
    for _, name in ipairs({ "pack.lua", "fold_table.lua", "places.sqlite", "tiles.mbtiles" }) do
        files[name] = dir .. "/" .. name
        if not exists(files[name]) then return nil, "missing" end
    end

    local manifest = manifest_of(files["pack.lua"])
    if not manifest
        or manifest.format ~= M.FORMAT or manifest.fold_rule ~= M.FOLD_RULE then
        return nil, "incompatible"
    end

    local fold_ok, F = pcall(fold.load, files["fold_table.lua"])
    if not fold_ok then return nil, "incompatible" end

    local places_db = sqldb.open(files["places.sqlite"])
    if not places_db then return nil, "incompatible" end
    local tiles_db = sqldb.open(files["tiles.mbtiles"])
    if not tiles_db then
        places_db:close()
        return nil, "incompatible"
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
