-- Where a book's scan is on the device, and keeping it with its book. Device-only.
--
-- It is beside KOReader's own data for the book, in the place the reader chose for that
-- (Book Metadata Location). KOReader takes only its own files along when a book is
-- renamed, moved or copied, or when that place is changed, so the scan is taken here.
local DocSettings = require("docsettings")
local lfs = require("libs/libkoreader-lfs")
local util = require("util")

local scanfile = {}

local function is_dir(dir) return dir ~= nil and dir ~= "" and lfs.attributes(dir, "mode") == "directory" end

-- The scan's files in dir: the scan, its backup and copies kept of it.
local function files_in(dir)
    local out, scan = {}, false
    if is_dir(dir) then
        for name in lfs.dir(dir) do
            if name:find("^whereabouts%.lua") or name:find("^historymap%.lua") then
                out[#out + 1] = name
                if not name:find("%.kept") then scan = true end
            end
        end
    end
    return out, scan
end

-- Whether KOReader's data of a book of another format is in dir: "novel.epub" and
-- "novel.pdf" share one folder. path: the book that does not count, or nil.
local function shared(dir, path)
    if not is_dir(dir) then return false end
    local own = path and "metadata." .. (path:match(".*%.(.+)") or "_") .. ".lua"
    for name in lfs.dir(dir) do
        if name:find("^metadata%..+%.lua$") and name ~= own then return true end
    end
    return false
end

-- The folder that has the scan of the book at path, wherever it was kept, or nil.
function scanfile.find(path)
    if type(path) ~= "string" or path == "" then return nil end
    local seen, places = {}, { false, "doc", "dir" }
    -- That one goes by what is in the book, which takes reading some of it: only if it is in use.
    if not DocSettings.isHashLocationEnabled or DocSettings.isHashLocationEnabled() then places[4] = "hash" end
    for _, place in ipairs(places) do
        local ok, dir = pcall(DocSettings.getSidecarDir, DocSettings, path, place or nil)
        if ok and dir and not seen[dir] then
            seen[dir] = true
            local _, scan = files_in(dir)
            if scan then return dir end
        end
    end
    return nil
end

local function copy(from, to)
    local f = io.open(from, "rb")
    local s = f and f:read("*a")
    if f then f:close() end
    if not s then return false end
    f = io.open(to, "wb")
    if not f then return false end
    local ok = f:write(s)
    return f:close() and ok and true or false
end

local function remove(dir, names)
    for _, name in ipairs(names) do os.remove(dir .. "/" .. name) end
    if names[1] then os.remove(dir) end -- only when nothing else is in it
end

-- Puts the scan of from in to, in place of one there. keep: from has it still. One that
-- cannot be put there stays where it is.
local function take(from, to, keep)
    local names = files_in(from)
    if not names[1] or from == to then return end
    util.makePath(to)
    local there = files_in(to)
    for _, name in ipairs(there) do os.rename(to .. "/" .. name, to .. "/before-" .. name) end
    local ok = true
    for _, name in ipairs(names) do ok = ok and copy(from .. "/" .. name, to .. "/" .. name) end
    for _, name in ipairs(ok and {} or names) do os.remove(to .. "/" .. name) end
    for _, name in ipairs(there) do
        if ok then os.remove(to .. "/before-" .. name) else os.rename(to .. "/before-" .. name, to .. "/" .. name) end
    end
    if ok and not keep then remove(from, names) end
end

-- Before the scan of the book at path is opened in dir: brings it there from where the
-- book's data was kept before.
function scanfile.bring(path, dir)
    if select(2, files_in(dir)) then return end
    local from = scanfile.find(path)
    if from and from ~= dir then take(from, dir, shared(from, path)) end
end

-- KOReader has renamed, moved or (copied) copied a book. from: scanfile.find before that.
function scanfile.follow(from, new_path, copied)
    local to = DocSettings:getSidecarDir(new_path)
    if not from or from == to then return end
    -- A scan there is of the book this one took the place of, or else of another format.
    if select(2, files_in(to)) and shared(to, new_path) then return end
    take(from, to, copied or shared(from))
end

-- KOReader has deleted the only book the scan in dir was of.
function scanfile.clear(dir)
    if not is_dir(dir) or shared(dir) then return end
    remove(dir, (files_in(dir)))
end

return scanfile
