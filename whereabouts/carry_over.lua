-- Whereabouts was called History Map until 0.7.0, and saved everything under that
-- name. This takes an old file or folder over under its new name: nothing is
-- copied, and nothing that has the new name already is touched.
local carry_over = {}

local function exists(path)
    local f = io.open(path, "rb")
    if f then f:close() return true end
    return false
end

-- Takes over a settings file, with KOReader's own backup of it (.old). Returns the path
-- to use, and whether there was an old file. One that cannot be renamed stays in use.
function carry_over.file(old, new)
    if exists(new) or exists(new .. ".old") then return new, false end
    if exists(old) then
        if not os.rename(old, new) then return old, true end
        if exists(old .. ".old") then os.rename(old .. ".old", new .. ".old") end
        return new, true
    end
    if exists(old .. ".old") then return os.rename(old .. ".old", new .. ".old") and new or old, true end
    return new, false
end

-- The same for a folder; inside is a file it has when it is the right one.
function carry_over.folder(old, new, inside)
    if exists(new .. "/" .. inside) or not exists(old .. "/" .. inside) then return new end
    return os.rename(old, new) and new or old
end

return carry_over
