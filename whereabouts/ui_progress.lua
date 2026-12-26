-- The progress screen of a running scan, with Gemini or offline (a mixin on
-- Whereabouts): chapters done, the chapters being worked on, what is happening
-- now, and Stop, Refresh and Close. The scan never waits for it. Device-only.
--
-- A run says where it is in these fields: phase (see STATUS), since (when that
-- began), now (the chapters in work, { ch, part, parts }), busy and retry_at
-- (a request that Google turned away) and said (Google's own words for that).
local ButtonDialog = require("ui/widget/buttondialog")
local UIManager = require("ui/uimanager")
local T = require("ffi/util").template
local _ = require("gettext")

local bookdata = require("whereabouts/bookdata")

local BULLET, INNER = "\226\128\162 ", "    \226\128\162 "
local MAX_LINES = 6 -- chapters listed by name
local MAX_TITLE = 30 -- letters of a title: one line each, so the buttons stay on the screen

-- "CHAPTER XIV. IN WHICH PHILEAS..." for a longer title.
local function shortened(title)
    local letters, stop = 0, nil
    for at in title:gmatch("()[^\128-\191]") do
        letters = letters + 1
        if letters == MAX_TITLE + 1 then stop = at - 1 break end
    end
    if not stop then return title end
    local cut = title:sub(1, stop)
    return (cut:match("^(.*%S)%s+%S*$") or cut) .. "..."
end

local M = {}

function M.install(Whereabouts)
    -- Says what run is doing from now on.
    function Whereabouts:scanPhase(run, phase, now)
        run.phase, run.since = phase, os.time()
        if now then run.now = now end
    end

    function Whereabouts:scanStatus(run)
        local waited = os.time() - (run.since or os.time())
        if run.phase == "busy" then
            return T(_("%1 Trying again in %2 s (%3 of 3)."), self:withoutKey(run.said or ""),
                math.max(0, (run.retry_at or 0) - os.time()), run.busy or 1)
        elseif run.phase == "key" then return _("Checking the Gemini key...")
        elseif run.phase == "asking" then return T(_("Waiting for Gemini's answer... (%1 s)"), waited)
        elseif run.phase == "checking" then return T(_("Gemini is checking all the places found... (%1 s)"), waited)
        elseif run.phase == "pinning" then return T(_("Gemini is pinning the places on the book's maps... (%1 s)"), waited)
        elseif run.phase == "saving" then return _("Saving the places found...")
        elseif run.phase == "offline" then return _("Looking up names in the offline place list...")
        end
        return _("Reading the chapters...")
    end

    function Whereabouts:scanProgressText(run)
        local out, offline = {}, run.scope == "offline"
        out[1] = self:scanName(self:scanKind(run))
        out[2] = ""
        out[3] = _("The scan is running in the background. You can keep reading.")
        out[4] = ""
        if run.scope == "labels" then
            out[#out + 1] = BULLET .. T(_("Progress: %1%, %2 of %3 maps done"),
                self:scanPercent(run.D, self:chapters():count()), #run.done, #run.todo)
        elseif run.scope ~= "chapter" and not run.only then
            local n = offline and run.n or run.D.ai.chapters
            local anew = run.rescan and run.fresh -- nothing of it yet
            out[#out + 1] = BULLET .. T(_("Progress: %1%, %2 of %3 chapters done"),
                anew and 0 or offline and self:offlinePercent(run.D, n) or self:scanPercent(run.D, n),
                anew and 0 or offline and (bookdata.scan_status(run.D, n)) or bookdata.ai_done(run.D, n), n)
        end
        if run.phase ~= "checking" and run.now and run.now[1] then
            out[#out + 1] = BULLET .. _("Current batch:")
            for i, p in ipairs(run.now) do
                if i == MAX_LINES and #run.now > MAX_LINES then
                    out[#out + 1] = INNER .. T(_("and %1 more"), #run.now - i + 1)
                    break
                end
                local name = shortened((self:chapterName(p.ch):gsub("^\226\128\156(.*)\226\128\157$", "%1")))
                if (p.parts or 1) > 1 then name = T(_("%1 (part %2 of %3)"), name, p.part, p.parts) end
                out[#out + 1] = INNER .. name
            end
        end
        out[#out + 1] = BULLET .. T(_("Status: %1"), self:scanStatus(run))
        return table.concat(out, "\n")
    end

    function Whereabouts:closeProgress()
        if self.progress then UIManager:close(self.progress) end
        self.progress = nil
    end

    -- Refresh opens it anew: the text may need more or fewer lines.
    function Whereabouts:showProgress()
        self:closeProgress()
        local run = self.ai
        if not run then return end
        local dialog
        dialog = ButtonDialog:new{
            title = self:scanProgressText(run),
            title_align = "left",
            buttons = { {
                { text = _("Stop Scan"), callback = function()
                    self:closeProgress()
                    run.by_reader = true
                    self:aiStop(run, run.scope == "offline" and _("Offline scan stopped.") or _("Scan stopped."), true)
                end },
                { text = _("Refresh"), callback = function() self:showProgress() end },
                { text = _("Close"), callback = function() self:closeProgress() end },
            } },
        }
        self.progress = dialog
        UIManager:show(dialog)
    end
end

return M
