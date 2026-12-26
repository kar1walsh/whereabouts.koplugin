-- Opens a book's saved Whereabouts file without ever putting it at risk: a
-- file that cannot be used is reported, and the caller saves nothing over it.
local LuaSettings = require("luasettings")
local bookdata = require("whereabouts/bookdata")

local bookstore = {}

local function read(path)
    local f = io.open(path, "rb")
    if not f then return nil end
    local s = f:read("*a")
    f:close()
    return s
end

-- Returns the book data, a problem ("unreadable" or "unexpected", or nil) and
-- the LuaSettings to save through. With an unreadable file the data is
-- KOReader's own backup (.old) when that is good, else an empty book. A good backup is
-- no problem once a copy of the damaged file is kept: then also returns that copy's
-- path, and restore must be called before anything is saved.
function bookstore.open(path)
    -- LuaSettings:open falls back to .old without saying so, and the next
    -- save would then lose the broken file. So the file is read here first.
    local settings, broken
    -- Nothing at all in it, as a device that lost its power can leave one: nothing to
    -- keep, so it is as if there were none.
    local f = io.open(path, "rb")
    if f then f:close() end
    local content = f and read(path)
    if f and (not content or content:find("[^%z%s]")) then
        local ok, t = pcall(dofile, path)
        if ok and type(t) == "table" then
            settings = LuaSettings:extend{ file = path, data = t }
        else
            broken = true
        end
    end
    settings = settings or LuaSettings:open(path)
    if type(settings.data) ~= "table" then settings.data = {} end
    local saved = settings:readSetting("data")
    local D, problem = bookdata.migrate(saved)
    if saved == nil and next(settings.data) ~= nil then problem = "unexpected" end
    if broken then
        local copy = not problem and type(saved) == "table" and bookstore.keep_copy(path)
        if copy then return D, nil, settings, copy end
        problem = "unreadable"
    end
    return D, problem, settings
end

-- Puts the backup's data in the place of a damaged file, of which open kept a copy. The
-- file is removed first: KOReader would make it the new backup, in the place of the good one.
function bookstore.restore(path, settings)
    os.remove(path)
    settings:flush()
end

-- Keeps a copy of the file beside it and returns the copy's path (an earlier
-- identical copy is reused), or nil when it could not be written.
function bookstore.keep_copy(path)
    local content = read(path)
    if not content then return nil end
    for i = 1, 100 do
        local copy = path .. ".kept" .. i
        local there = read(copy)
        if there == content then return copy end
        if not there then
            local f = io.open(copy, "wb")
            if not f then return nil end
            local ok = f:write(content)
            f:close()
            return ok and read(copy) == content and copy or nil
        end
    end
    return nil
end

return bookstore
