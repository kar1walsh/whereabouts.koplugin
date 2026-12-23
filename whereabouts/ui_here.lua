-- Which books are on this device (a mixin on Whereabouts). Device-only (KOReader UI modules).
--
-- My Atlas shows the places of the books that are here. Those of a book that was deleted,
-- or is only on another of the reader's devices, stay in the file and are shown when the
-- book is here (again). A book's scan goes where the book goes, and with it when it is deleted.
local DataStorage = require("datastorage")
local DocSettings = require("docsettings")
local LuaSettings = require("luasettings")
local UIManager = require("ui/uimanager")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local util = require("util")
local _ = require("gettext")

local scanfile = require("whereabouts/scanfile")

local FILE = "/whereabouts_places.lua" -- files[path] = { id, size, modified }: books seen here; never sent
local DEPTH = 12

local M = {}

local function open_file()
    local file = LuaSettings:open(DataStorage:getSettingsDir() .. FILE)
    local files = file:readSetting("files")
    return file, type(files) == "table" and files or {}
end

local function same(known, attr)
    return type(known) == "table" and attr and attr.mode == "file" and known[2] == attr.size and known[3] == attr.modification
end

-- What a book goes by (ui_sync's bookId): as KOReader noted it, or from what is in the file.
local function id_of(path)
    local ok, id = pcall(function()
        local sidecar = DocSettings:findSidecarFile(path)
        return sidecar and DocSettings.openSettingsFile(sidecar):readSetting("partial_md5_checksum")
    end)
    return ok and id or util.partialMD5(path) or path
end

local FINISHED = 0.99 -- as in ui_collection
local END = 1e9 -- as in ui_collection: the place in a book that was finished
local progress = {} -- [sidecar file] = { its time, whether the book is finished }

-- Whether KOReader has the book at path as finished: marked so, or read to the end.
local function marked_finished(path)
    local ok, done = pcall(function()
        local sidecar = DocSettings:findSidecarFile(path)
        if not sidecar then return false end
        local time = lfs.attributes(sidecar, "modification")
        local known = progress[sidecar]
        if known and time and known[1] == time then return known[2] end
        local about = DocSettings.openSettingsFile(sidecar)
        local yes = (about:readSetting("summary") or {}).status == "complete"
            or (about:readSetting("percent_finished") or 0) >= FINISHED
        progress[sidecar] = { time, yes }
        return yes
    end)
    return ok and done
end

function M.install(Whereabouts)

    -- Whether My Atlas leaves out the books the reader has not finished.
    function Whereabouts:atlasFinished() return self.settings:isTrue("atlas_finished") end

    -- Those of books that are finished: KOReader says so, or the reader has come to the
    -- last chapter, here or on another device.
    function Whereabouts:finishedBooks(books)
        local paths, out = {}, {}
        local _file, files = open_file()
        for path, known in pairs(files) do
            if type(known) == "table" and known[1] then
                paths[known[1]] = paths[known[1]] or {}
                table.insert(paths[known[1]], path)
            end
        end
        local ui = self.ui
        local open = ui and ui.document and ui.document.file
        local open_id = open and (self:bookId() or open)
        for id, b in pairs(books) do
            local pos, n = b.pos or {}, b.chapters or 0
            local done = (pos.off or 0) >= END or n > 1 and (pos.ch or 0) >= n
            if not done and id == open_id then
                pcall(function()
                    done = ui:getCurrentPage() / ui.document:getPageCount() >= FINISHED
                        or (ui.doc_settings:readSetting("summary") or {}).status == "complete"
                end)
            end
            for _i, path in ipairs(not done and (paths[id] or { id }) or {}) do done = done or marked_finished(path) end
            if done then out[id] = b end
        end
        return out
    end

    -- Every book of the reader's, here or not.
    function Whereabouts:atlasAll() return self.settings:isTrue("atlas_all") end

    -- The ids of the books known to be here, from those seen before and KOReader's history.
    function Whereabouts:booksHere()
        local file, files = open_file()
        local here, changed = {}, false
        for path, known in pairs(files) do
            if same(known, lfs.attributes(path)) then here[known[1]] = true
            else files[path], changed = nil, true end
        end
        for _i, item in ipairs(require("readhistory").hist) do
            local attr = not files[item.file] and lfs.attributes(item.file)
            if attr and attr.mode == "file" then
                local id = id_of(item.file)
                files[item.file], changed = { id, attr.size, attr.modification }, true
                here[id] = true
            end
        end
        if changed then
            file:saveSetting("files", files)
            file:flush()
        end
        local doc = self.ui and self.ui.document
        if doc and doc.file then here[self:bookId() or doc.file], here[doc.file] = true, true end
        return here
    end

    -- The books in the reader's home folder that were never looked at.
    local function not_seen(files)
        local registry, out = require("document/documentregistry"), {}
        local function look(dir, depth)
            local ok, iter, state = pcall(lfs.dir, dir)
            if not ok then return end
            for name in iter, state do
                local path = dir .. "/" .. name
                if name:sub(1, 1) ~= "." and not name:find("%.sdr$") and not name:find("%.koplugin$") then
                    local mode = lfs.attributes(path, "mode")
                    if mode == "directory" and depth < DEPTH and name ~= "koreader" and name ~= "system" then look(path, depth + 1)
                    elseif mode == "file" and not files[path] and registry:hasProvider(path) then out[#out + 1] = path end
                end
            end
        end
        local home = G_reader_settings:readSetting("home_dir") or require("device").home_dir
        if home then look((home:gsub("/+$", "")), 1) end
        return out
    end

    -- Looks in the home folder for books of the atlas that are not known to be here, such
    -- as one that was scanned on another device. Once each file: then it is known.
    function Whereabouts:findBooks()
        if self:atlasAll() then return end
        local here, wanted, some = self:booksHere(), {}, false
        for id in pairs(self:collectedBooks()) do if not here[id] then wanted[id], some = true, true end end
        if not some then return end
        local file, files = open_file()
        local list = not_seen(files)
        if not list[1] then return end
        local wait = #list > 20 and require("ui/widget/infomessage"):new{ text = _("Looking for your books…") }
        if wait then
            UIManager:show(wait)
            UIManager:forceRePaint()
        end
        for _i, path in ipairs(list) do
            local attr = lfs.attributes(path)
            if attr then files[path] = { id_of(path), attr.size, attr.modification } end
        end
        file:saveSetting("files", files)
        file:flush()
        if wait then UIManager:close(wait) end
    end

    -- Every book here that can have a map, once: { { path, id } }, those that have one first.
    -- KOReader's data of a book is only read. rest: called between the books.
    function Whereabouts:scannableBooks(rest)
        self:booksHere()
        local _file, files = open_file()
        local new = not_seen(files)
        for _i, path in ipairs(new) do
            rest()
            local attr = lfs.attributes(path)
            if attr then files[path] = { id_of(path), attr.size, attr.modification } end
        end
        if new[1] then
            -- Opened anew: something else may have been saved in it meanwhile.
            local file, now = open_file()
            for _i, path in ipairs(new) do now[path] = files[path] end
            file:saveSetting("files", now)
            file:flush()
        end
        local registry, paths = require("document/documentregistry"), {}
        for path in pairs(files) do paths[#paths + 1] = path end
        table.sort(paths)
        local with, without, seen = {}, {}, {}
        for _i, scanned in ipairs({ true, false }) do
            for _j, path in ipairs(paths) do
                rest()
                local id = files[path][1]
                -- Of two copies of a book, the one with the map. One that goes by its place
                -- on this device means nothing to another.
                if not seen[id] and id ~= path and (scanfile.find(path) ~= nil) == scanned then
                    local ok, provider = pcall(registry.getProvider, registry, path)
                    if ok and provider and type(provider.getTextFromXPointers) == "function" then
                        seen[id] = true
                        local list = scanned and with or without
                        list[#list + 1] = { path = path, id = id }
                    end
                end
            end
        end
        for _i, book in ipairs(without) do with[#with + 1] = book end
        return with
    end

    -- The books My Atlas is made of.
    function Whereabouts:atlasBooks()
        local books = self:collectedBooks()
        if self:atlasFinished() then books = self:finishedBooks(books) end
        if self:atlasAll() then return books end
        local ok, here = pcall(self.booksHere, self)
        if not ok then
            logger.warn("Whereabouts: which books are here is not known:", here)
            return books
        end
        local out = {}
        for id, b in pairs(books) do
            if here[id] or id:find("/", 1, true) and lfs.attributes(id, "mode") == "file" then out[id] = b end
        end
        return out
    end

    -- The last book's sleep screen goes by its file (ui_sleep's sleepRemember).
    local function renamed(path, new_path)
        local settings = LuaSettings:open(DataStorage:getSettingsDir() .. "/whereabouts.lua")
        local last = settings:readSetting("sleep_last")
        if type(last) ~= "table" or last.file ~= path then return end
        last.file = new_path
        settings:saveSetting("sleep_last", last)
        settings:flush()
    end

    -- However a book is deleted, renamed, moved or copied in KOReader, its own data is
    -- dealt with here; the scan goes with it.
    if DocSettings.whereabouts_updateLocation or not DocSettings.updateLocation then return end
    DocSettings.whereabouts_updateLocation = DocSettings.updateLocation
    DocSettings.updateLocation = function(path, new_path, copied, ...)
        local found, dir = pcall(scanfile.find, path)
        local out = { DocSettings.whereabouts_updateLocation(path, new_path, copied, ...) }
        local ok, err = pcall(function()
            if new_path then
                if found and dir then scanfile.follow(dir, new_path, copied) end
                if not copied and new_path ~= path then renamed(path, new_path) end
            elseif found and dir and lfs.attributes(path, "mode") == nil then scanfile.clear(dir) end
        end)
        if not ok then logger.warn("Whereabouts: a book's scan did not go with it:", err) end
        return unpack(out)
    end
end

return M
