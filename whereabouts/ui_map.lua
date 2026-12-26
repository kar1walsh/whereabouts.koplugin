-- Download Map: the Settings entry, the question when there is no map yet, and
-- the download itself (a mixin on Whereabouts; the work is in map_download).
-- Device-only (KOReader UI modules); the flow spec runs it under stand-ins.
local ConfirmBox = require("ui/widget/confirmbox")
local DataStorage = require("datastorage")
local InfoMessage = require("ui/widget/infomessage")
local UIManager = require("ui/uimanager")
local logger = require("logger")
local time = require("ui/time")
local T = require("ffi/util").template
local _ = require("gettext")

local map_download = require("whereabouts/map_download")

local POLL = 2       -- seconds between looks at the download
local SLICE = 0.08   -- seconds of unpacking at a time
local PAUSE = 0.02

local CARRY_ON = _("The download so far is kept. Choose Download World Map under Settings to carry on.")
local PROBLEMS = {
    offline = _("The map could not be reached. Check the Wi-Fi.") .. " " .. CARRY_ON,
    lost = _("The connection was lost.") .. " " .. CARRY_ON,
    insecure = _("The connection is not secure, so the map was not downloaded. Check the date and time of this device, and whether the Wi-Fi asks you to sign in."),
    gone = _("The map could not be downloaded from its address. Try again later, or look for a newer version of Whereabouts."),
    full = _("There is not enough free space for the map. Free some space, then choose Download World Map under Settings again."),
    damaged = _("The downloaded map was damaged and has been removed. Choose Download World Map under Settings to try again."),
    old = _("This version of KOReader is too old to unpack the map. Update KOReader, then choose Download World Map under Settings."),
    install = _("The new map could not be put in place. Restart KOReader, then choose Download World Map under Settings again."),
}

local function info(text) UIManager:show(InfoMessage:new{ text = text }) end
local function megabytes(n) return math.ceil(n / 1000000) end
local function percent(x) return math.floor(x * 100) end

return {
    install = function(Whereabouts)
        -- The download for this KOReader. Replaced by the specs.
        function Whereabouts:mapDownload()
            if not self.map_files then
                local dir = DataStorage:getDataDir()
                self.map_files = map_download.new{ dir = dir, name = "whereabouts_pack", cache = dir .. "/cache/whereabouts",
                    free = function(path)
                        local ok, usage = pcall(function() return require("util").diskUsage(path) end)
                        return ok and usage and usage.available or nil
                    end }
            end
            return self.map_files
        end

        -- The version of the map that is here, or nil.
        function Whereabouts:mapVersion()
            if self.pack then return tostring(self.pack.manifest.version) end
            return require("whereabouts/pack").version(self:packDir())
        end

        function Whereabouts:mapMenuText()
            local run, files = self.map_run, self:mapDownload()
            if run then
                if run.unpacking then return _("Unpacking the World Map…") end
                return T(_("Downloading World Map: %1%"), percent(files.progress()))
            end
            local here, size = self:mapVersion(), megabytes(files.map.bytes)
            if here and not map_download.older(here, files.map.version) then return T(_("World Map: %1 (Up to Date)"), here) end
            local part = files.progress()
            if part > 0 then return T(_("Download World Map (%1% Done)"), percent(part)) end
            if here then return T(_("Update World Map (%1 MB)"), size) end
            return T(_("Download World Map (%1 MB)"), size)
        end

        function Whereabouts:mapOutdated()
            local here = self:mapVersion()
            return here ~= nil and map_download.older(here, self:mapDownload().map.version)
        end

        function Whereabouts:mapAboutText(version)
            if map_download.older(version, self:mapDownload().map.version) then
                return T(_("World Map %1 (a newer one is under Settings)"), version)
            end
            return T(_("World Map %1 (Up to Date)"), version)
        end

        -- A newer map than the one here: asks once for each version. True when it asked.
        function Whereabouts:offerMapUpdate()
            local version = self:mapDownload().map.version
            if self.map_run or not self:mapOutdated()
                or self.settings:readSetting("map_update_offered") == version then return false end
            self.settings:saveSetting("map_update_offered", version)
            self.settings:flush()
            self:mapMenuTap()
            return true
        end

        -- why (optional): what to say first. problem: "missing" when that is all it says.
        function Whereabouts:mapMenuTap(why, problem)
            local run, files = self.map_run, self:mapDownload()
            if run and run.unpacking then return info(_("The map is being unpacked. This takes a minute or two. You can keep reading.")) end
            if run then
                return UIManager:show(ConfirmBox:new{
                    text = T(_("The map is downloading: %1%. You can keep reading."), percent(files.progress())),
                    cancel_text = _("Close"),
                    ok_text = _("Stop Download"),
                    ok_callback = function() self:mapStop(_("The download has stopped.") .. " " .. CARRY_ON) end,
                })
            end
            local here = self:mapVersion()
            local size = megabytes(files.map.bytes * (1 - files.progress()))
            if not here and (not why or problem == "missing") and self:inSetup() then
                return self:setupMap(math.max(1, size), files.progress() > 0)
            end
            local text
            if why then text = why
            elseif not here then text = _("Whereabouts needs its world map.")
            elseif map_download.older(here, files.map.version) then
                text = T(_("A newer map is available: %1. You have %2. Scanned books keep their places."), files.map.version, here)
            else
                text = T(_("You have the latest map (%1). Download it again only if it is damaged."), here)
            end
            UIManager:show(ConfirmBox:new{
                text = text .. "\n\n" .. T(_("The download is %1 MB, over Wi-Fi. You can keep reading."), math.max(1, size)),
                ok_text = _("Download"),
                ok_callback = function() UIManager:nextTick(function() self:mapStart() end) end,
            })
        end

        -- setup: as the first step of the guided setup, which then goes on.
        function Whereabouts:mapStart(setup)
            if self.map_run then return end
            local ok, waits, connected = pcall(function()
                local manager = require("ui/network/manager")
                local linked = manager:isConnected()
                return manager:willRerunWhenOnline(function() self:mapStart(setup) end), linked
            end)
            if ok and waits then
                if connected then info(_("Wi-Fi is on, but there is no internet connection yet. Try again in a moment.")) end
                return
            end
            local files = self:mapDownload()
            local lacking = files.lacking()
            if lacking then
                return info(T(_("There is not enough free space for the map. Free another %1 MB, then try again."), megabytes(lacking)))
            end
            local started, why = files.start()
            if not started then return info(PROBLEMS[why]) end
            local run = { setup = setup }
            self.map_run = run
            UIManager:preventStandby()
            run.said = InfoMessage:new{ text = _("The map is downloading. Keep reading; you'll be told when it's ready.") }
            UIManager:show(run.said)
            self:mapLater(run, files.poll_seconds or POLL, "mapPoll")
        end

        -- Ends the download or the unpacking. text: what to tell the reader (nil: nothing).
        function Whereabouts:mapStop(text)
            if not self.map_run then return end
            local unpacking = self.map_run.unpacking
            if self.map_run.said then UIManager:close(self.map_run.said) end -- else it stays above what comes next
            self.map_run = nil
            UIManager:allowStandby()
            local files = self:mapDownload()
            files.cancel()
            if unpacking then files.tidy() end
            if text then info(text) end
        end

        -- Runs a step of this download later; an error ends it, not KOReader.
        function Whereabouts:mapLater(run, seconds, method)
            UIManager:scheduleIn(seconds, function()
                if self.map_run ~= run then return end
                local ok, err = pcall(self[method], self, run)
                if ok then return end
                logger.warn("Whereabouts: map download failed:", err)
                err = tostring(err)
                self:mapStop(err:find("^full") and PROBLEMS.full or err == "old" and PROBLEMS.old or PROBLEMS.damaged)
            end)
        end

        function Whereabouts:mapPoll(run)
            local files = self:mapDownload()
            local ok, why, details = files.poll()
            if ok == nil then return self:mapLater(run, files.poll_seconds or POLL, "mapPoll") end
            if not ok then
                logger.warn("Whereabouts: map download failed:", why, details)
                return self:mapStop(PROBLEMS[why])
            end
            run.unpacking = true
            local slice = time.s(SLICE)
            run.co = coroutine.create(function()
                files.unpack(function()
                    if time.since(run.began) >= slice then coroutine.yield() end
                end)
            end)
            self:mapLater(run, PAUSE, "mapUnpack")
        end

        function Whereabouts:mapUnpack(run)
            run.began = time.now()
            local ok, err = coroutine.resume(run.co)
            if not ok then error(err, 0) end
            self:mapLater(run, PAUSE, coroutine.status(run.co) == "dead" and "mapInstall" or "mapUnpack")
        end

        -- The map in use is changed only when nothing is showing or reading it.
        function Whereabouts:mapInstall(run)
            if self.ai or self.view or self.list then return self:mapLater(run, POLL, "mapInstall") end
            self:closePack()
            if not self:mapDownload().install() then return self:mapStop(PROBLEMS.install) end
            self:mapStop(not run.setup and _("The map is ready.") or nil)
            if run.setup then self:guarded("setupKey") end
        end
    end,
}
