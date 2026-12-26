-- Gets the offline map (see pack.lua) from the internet: one curl download in the
-- background, or without curl (Kobo, Android) KOReader's own connection moved on
-- at each poll (see net.lua). Either can be carried on later. The map is then
-- unpacked beside the one in use and put in its place only when it is whole. No UI here.
local net = require("whereabouts/net")
local pack = require("whereabouts/pack")

local M = {}

-- The map this version of the plugin offers. bytes: of the zip file; unpacked: of
-- its files. A newer map comes with a newer plugin: nothing is looked up online.
M.CURRENT = {
    version = "2026.12.2",
    url = "https://github.com/kar1walsh/whereabouts-map/releases/download/2026.12.2/whereabouts_pack_2026.12.2.zip",
    bytes = 61383114,
    unpacked = 121439609,
    -- Sizes of its larger files, to tell a map that was not copied whole.
    files = { ["places.sqlite"] = 101769216, ["tiles.mbtiles"] = 19656704, ["fold_table.lua"] = 12954 },
}
-- Free space to leave over.
M.SPARE = 20 * 1024 * 1024

local FILES = { ["ATTRIBUTION.txt"] = true, ["fold_table.lua"] = true, ["places.sqlite"] = true,
    ["tiles.mbtiles"] = true, ["pack.lua"] = true }
local SLICE = 256 * 1024

local function quote(s) return "'" .. tostring(s):gsub("'", "'\\''") .. "'" end

local function size_of(path)
    local f = io.open(path, "rb")
    if not f then return nil end
    local n = f:seek("end")
    f:close()
    return n
end

local function read_file(path)
    local f = io.open(path, "rb")
    if not f then return nil end
    local s = f:read("*a") or ""
    f:close()
    return s
end

-- Whether version a ("2026.12.2") is older than b.
function M.older(a, b)
    local x, y = {}, {}
    for n in tostring(a):gmatch("%d+") do x[#x + 1] = tonumber(n) end
    for n in tostring(b):gmatch("%d+") do y[#y + 1] = tonumber(n) end
    for i = 1, math.max(#x, #y) do
        if (x[i] or 0) ~= (y[i] or 0) then return (x[i] or 0) < (y[i] or 0) end
    end
    return false
end

-- What unzip needs of KOReader; raises where it is missing.
local function unzipper()
    local ffi = require("ffi")
    local archiver = require("ffi/archiver")
    require("ffi/loadlib")
    return ffi, archiver, ffi.loadlib("archive", "13")
end

-- The files of a zip, read a slice at a time with KOReader's own library:
-- each(name, size, read) is called for every file; read() gives the next bytes,
-- nil at its end, or raises when the file is damaged.
local function unzip(path, each)
    -- Older versions of KOReader don't have it: nothing is wrong with the download.
    local able, ffi, archiver, lib = pcall(unzipper)
    if not able then error("old", 0) end
    local reader = archiver.Reader:new()
    if not reader:open(path) then error("cannot open the zip file", 0) end
    local buffer = ffi.new("char[?]", SLICE)
    local ok, err = pcall(function()
        for entry in reader:iterate() do
            if entry.mode == "file" then
                each(entry.path, tonumber(entry.size), function()
                    local n = tonumber(lib.archive_read_data(reader.archive, buffer, SLICE))
                    if n < 0 then error("damaged zip file", 0) end
                    return n > 0 and ffi.string(buffer, n) or nil
                end)
            end
        end
        if reader.err then error(reader.err, 0) end
    end)
    reader:close()
    if not ok then error(err, 0) end
end

-- opts: dir (where the map's folder is), name (of that folder), cache (a folder for the
-- download); curl (false: none), request (for net.request), exec, unzip, map, free(dir)
-- and protocol for the specs.
function M.new(opts)
    local D = {}
    local exec = opts.exec or os.execute
    local map = opts.map or M.CURRENT
    local home = opts.dir .. "/" .. opts.name
    local fresh, old = home .. ".new", home .. ".old"
    local base = opts.cache .. "/map-" .. map.version
    local part, pid, done, errs = base .. ".zip", base .. ".pid", base .. ".done", base .. ".err"
    local starts = 0
    local poll_net

    D.map = map
    -- Seconds between polls while KOReader's own connection downloads; nil with curl.
    D.poll_seconds = nil
    local req -- that connection

    local function remove_folder(path) os.execute("rm -rf " .. quote(path)) end

    -- KOReader may stop between the two renames of install(): puts right what that left.
    function D.recover()
        if size_of(home .. "/pack.lua") then return end
        for _, from in ipairs({ fresh, old }) do
            if size_of(from .. "/pack.lua") and os.rename(from, home) then return end
        end
    end

    -- How much of the download is here, from 0 to 1.
    function D.progress()
        return math.min(1, (size_of(part) or 0) / map.bytes)
    end

    -- Bytes of free space that are lacking, or nil.
    function D.lacking()
        local free = opts.free and opts.free(opts.dir)
        if not free then return nil end
        local need = map.unpacked + map.bytes - (size_of(part) or 0) + M.SPARE
        return need > free and need - free or nil
    end

    -- Stops curl and waits until it is gone, so that two never write the same file; one left by a KOReader that was killed counts too. What is
    -- downloaded stays. A number used again by another program is left alone.
    function D.cancel()
        if req then
            req:close()
            req = nil
        end
        local n = (read_file(pid) or ""):match("%d+")
        if n and not read_file(done) then
            exec("{ tr '\\000' ' ' < /proc/" .. n .. "/cmdline || ps -ww -p " .. n .. " -o args=; } 2>/dev/null | grep -qF "
                .. quote(part) .. " && kill " .. n .. " && for i in 1 2 3 4 5 6 7 8 9 10; do kill -0 " .. n
                .. " 2>/dev/null || break; sleep 0.1 2>/dev/null || sleep 1; done")
        end
        os.remove(pid)
    end

    -- Starts or carries on the download. Returns true, or false and "old": this KOReader
    -- could not unpack it.
    function D.start()
        if not opts.unzip and not pcall(unzipper) then return false, "old" end
        local curl = opts.curl
        if curl == nil then
            local ok, pipe = pcall(io.popen, "command -v curl 2>/dev/null", "r")
            curl = ok and pipe and pipe:read("*l")
            if ok and pipe then pipe:close() end
        end
        os.execute("mkdir -p " .. quote(opts.cache))
        D.cancel()
        os.remove(done)
        os.remove(errs)
        -- A name of its own: the shell of a curl that was stopped still writes to its old one.
        starts = starts + 1
        done = string.format("%s.done-%d-%d", base, os.time(), starts)
        if size_of(part) == map.bytes then
            local f = io.open(done, "wb")
            if f then f:write("0\n") f:close() end
            return true
        end
        if not curl or curl == "" then
            D.poll_seconds = 0.1
            req = (opts.request or net.request){ url = map.url, file = part, offset = size_of(part) or 0,
                follow = true, connect_seconds = 20, slow = { bytes = 500, seconds = 60 } }
            return true
        end
        D.poll_seconds = nil
        exec("( " .. quote(curl) .. " --disable --silent --show-error --fail --location --ipv4 --http1.1"
            .. " --proto " .. quote("=" .. (opts.protocol or "https"))
            .. " --connect-timeout 20 --speed-limit 500 --speed-time 60 --continue-at -"
            .. " -o " .. quote(part) .. " " .. quote(map.url) .. " 2>" .. quote(errs)
            .. " & echo $! > " .. quote(pid) .. "; wait $!; echo $? > " .. quote(done) .. " ) >/dev/null 2>&1 &")
        return true
    end

    -- poll() for KOReader's own connection.
    poll_net = function()
        local r = req:step(0.05)
        if not r then return nil end
        req = nil
        local have = size_of(part) or 0
        local details = "no curl: " .. tostring(r.error or ("HTTP " .. tostring(r.status))) .. " " .. tostring(r.detail or "")
            .. ", " .. have .. " of " .. map.bytes .. " bytes"
        if have == map.bytes and not r.error then return true end
        if have > map.bytes or r.error == "damaged" or r.status == 416 then
            os.remove(part) -- not this map, or it cannot be carried on
            return false, "damaged", details
        end
        local why
        if not r.error then why = (r.status == 200 or r.status == 206) and "lost" or "gone"
        elseif r.error == "timeout" then why = r.connected and "lost" or "offline"
        elseif r.error == "offline" or r.error == "insecure" or r.error == "full" then why = r.error
        else why = "lost" end
        return false, why, details
    end

    -- nil while it runs; then true, or false, why and details for the log. why: "offline",
    -- "lost" (carry on later), "insecure", "gone" (not at its address), "full", "damaged".
    function D.poll()
        if req then return poll_net() end
        local code = tonumber((read_file(done) or ""):match("%d+"))
        if not code then return nil end
        local have = size_of(part) or 0
        local details = "curl exit code " .. code .. ", " .. have .. " of " .. map.bytes .. " bytes " .. (read_file(errs) or ""):sub(1, 300)
        for _, path in ipairs({ pid, done, errs }) do os.remove(path) end
        if have == map.bytes then return true end
        if have > map.bytes or code == 33 or code == 36 then
            os.remove(part) -- not this map, or it cannot be carried on
            return false, "damaged", details
        end
        local why = (code == 5 or code == 6 or code == 7) and "offline" or (code == 35 or code == 60) and "insecure"
            or code == 22 and "gone" or code == 23 and "full" or "lost"
        return false, why, details
    end

    -- Unpacks the download beside the map in use. step() is called often and may yield.
    -- Raises when it cannot be used: "full", "old" or "damaged" starts the message.
    function D.unpack(step)
        remove_folder(fresh)
        os.execute("mkdir -p " .. quote(fresh))
        local ok, err = pcall(function()
            local found = {}
            ;(opts.unzip or unzip)(part, function(path, size, read)
                local name = path:match("[^/]+$")
                if not FILES[name] or found[name] then return end
                found[name] = true
                -- pack.lua gets its name last: a folder that has it is whole.
                local f = io.open(fresh .. "/" .. (name == "pack.lua" and "pack.tmp" or name), "wb")
                if not f then error("full", 0) end
                local n = 0
                local good, why = pcall(function()
                    for bytes in read do
                        if not f:write(bytes) then error("full", 0) end
                        n = n + #bytes
                        step()
                    end
                    if not f:flush() then error("full", 0) end
                end)
                f:close()
                if not good then error(why, 0) end
                if n ~= size then error("damaged: " .. name, 0) end
            end)
            for name in pairs(FILES) do if not found[name] then error("damaged: no " .. name, 0) end end
            if not os.rename(fresh .. "/pack.tmp", fresh .. "/pack.lua") then error("full", 0) end
            local P, code = pack.open(fresh)
            if not P then error("damaged: " .. code, 0) end
            local version = P.manifest.version
            local readable = pcall(function() P.places_db:rows("SELECT norm FROM names LIMIT 1") end)
            P:close()
            if version ~= map.version or not readable then error("damaged: version " .. tostring(version), 0) end
        end)
        if ok then return end
        remove_folder(fresh)
        err = tostring(err)
        if err:sub(1, 4) ~= "full" and err ~= "old" then os.remove(part) end
        error(err, 0)
    end

    -- Removes what an unpacking that was stopped has left.
    function D.tidy() remove_folder(fresh) end

    -- Puts the unpacked map in place of the old one, which must be closed. Returns
    -- whether it worked; if not, the old one is still there.
    function D.install()
        remove_folder(old)
        local had = size_of(home .. "/pack.lua") ~= nil
        if had then
            if not os.rename(home, old) then return false end
        else
            remove_folder(home) -- part of a map, copied by hand
        end
        if not os.rename(fresh, home) then
            if had then os.rename(old, home) end
            return false
        end
        remove_folder(old)
        os.execute("rm -f " .. quote(base) .. ".*")
        return true
    end

    return D
end

return M
