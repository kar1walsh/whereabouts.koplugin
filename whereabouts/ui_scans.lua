-- How complete the scans of a book are, and the menu entries that say so (a
-- mixin on Whereabouts). Device-only (KOReader UI modules).
--
-- A book's map is complete when Gemini has answered for every chapter, has
-- checked all the places together, and has pinned them on the book's own maps.
local T = require("ffi/util").template
local _ = require("gettext")

local bookdata = require("whereabouts/bookdata")

-- The chapters are by far the most work; the final check and the maps share the rest.
local CHAPTERS, LAST = 90, 10

local M = {}

function M.install(Whereabouts)
    -- How much of the book's map is done, in whole percent: 100 only when all of it is.
    function Whereabouts:scanPercent(D, n)
        local done = bookdata.ai_done(D, n)
        if done == 0 or n == 0 then return 0 end
        local all, unread = self:mapsToPin(D)
        if not next(D.places) then unread = {} end
        local checked = done >= n and not self:aiUnchecked(D)
        if checked and not unread[1] then return 100 end
        local steps = 1 + #all
        local last = (checked and 1 or 0) + #all - #unread
        return math.max(1, math.min(99, math.floor(CHAPTERS * math.min(done, n) / n + LAST * last / steps)))
    end

    function Whereabouts:offlinePercent(D, n)
        if n == 0 or not D.scan.offline or bookdata.list_changed(D, "offline", n) then return 0 end
        local done = bookdata.scan_status(D, n)
        if done >= n then return 100 end
        return done == 0 and 0 or math.max(1, math.floor(100 * done / n))
    end

    -- The current chapter: 0 or 100, or the share of a long one that is done.
    function Whereabouts:chapterPercent(D, n)
        local pos, known = self:currentPos()
        if not known then return 0 end
        local A = D.ai or {}
        if bookdata.list_changed(D, "ai", n) then return 0 end
        if (A.done or {})[pos.ch] and not (A.redo or {})[pos.ch] then
            return math.floor(100 * (1 - bookdata.refused_share(D, pos.ch)))
        end
        local part = (A.partial or {})[pos.ch]
        if not part or not part.parts or part.parts == 0 then return 0 end
        return math.floor(100 * (part.parts_done or 0) / part.parts)
    end

    local NAMES = {
        book = _("Scan Book for Places"), offline = _("Scan Offline"),
        chapter = _("Scan Chapter"),
    }
    local RUNNING = {
        book = _("Scanning Book: %1%%2"), offline = _("Scanning Offline: %1%%2"),
        chapter = _("Scanning Chapter%2"), offline_chapter = _("Scanning Chapter Offline%2"),
    }

    function Whereabouts:scanName(kind) return NAMES[kind] end

    -- Which of the three entries run belongs to. Pinning is the end of a book's scan.
    function Whereabouts:scanKind(run)
        if run.scope == "offline" then return "offline" end
        return run.scope == "chapter" and "chapter" or "book"
    end

    function Whereabouts:scanMenuText(kind)
        local run = self.ai
        local mine = run and self:scanKind(run) == kind
        local ok, percent = pcall(function()
            local C = self:chapters()
            if not C:supported() then return 0 end
            local D, n = mine and run.D or self:getBook(), C:count()
            if kind == "book" then return mine and run.rescan and run.fresh and 0 or self:scanPercent(D, n) end
            if kind == "offline" then return self:offlinePercent(D, n) end
            return self:chapterPercent(D, n)
        end)
        if not ok then percent = 0 end
        if mine then
            return T(RUNNING[run.scope == "offline" and run.only and "offline_chapter" or kind], percent, run.busy and T(_(", Retry %1 of 3"), run.busy) or "")
        end
        if percent == 0 then return NAMES[kind] end
        if percent >= 100 then return T(_("%1 (100%)"), NAMES[kind]) end
        return T(_("%1 (%2%, Not Complete)"), NAMES[kind], percent)
    end

    function Whereabouts:scanMenuTap(kind)
        local run = self.ai
        if run and self:scanKind(run) == kind then return self:guarded("showProgress") end
        if kind == "offline" then
            if run or not self:chapters():supported() then return self:guarded("offlineScan") end
            return self:chooseNext(_("What do you want to scan offline?"), {
                { { _("Whole Book"), function() self:guarded("offlineScan") end } },
                { { _("This Chapter"), function() self:guarded("offlineScan", true) end } },
            })
        end
        self:guarded("aiScan", kind)
    end
end

return M
