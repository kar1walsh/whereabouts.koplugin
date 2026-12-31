-- The offer to scan on a book's first map, what a finished scan asks, and Scan
-- Offline (a mixin on Whereabouts). Device-only (KOReader UI modules).
--
-- The offline scan finds the names of the map pack's place list in the book:
-- no internet, no key, nothing sent. It runs as a scan of ui_ai.lua does
-- (self.ai, scope "offline"), in the same slices, so only one scan runs at a
-- time and stopping or closing the book ends either. Its results are a layer
-- of their own (source "scan", progress in D.scan): see viewmodel.visible.
local ButtonDialog = require("ui/widget/buttondialog")
local ConfirmBox = require("ui/widget/confirmbox")
local InfoMessage = require("ui/widget/infomessage")
local UIManager = require("ui/uimanager")
local T = require("ffi/util").template
local _ = require("gettext")
local N_ = _.ngettext

local bookdata = require("whereabouts/bookdata")
local rank = require("whereabouts/rank")
local scan = require("whereabouts/scan")
local viewmodel = require("whereabouts/viewmodel")

local PAUSE = 0.02
local AUTO_TRIES = 3
local SAVE_EVERY = 5 -- chapters: what a sudden end of KOReader can cost

local function info(text)
    UIManager:show(InfoMessage:new{ text = text })
end

local M = {}

function M.install(Whereabouts)
    -- rows: lists of { text, what it does or nil }, one list for each line of buttons.
    function Whereabouts:chooseNext(text, rows)
        local dialog
        local buttons = {}
        for i, row in ipairs(rows) do
            buttons[i] = {}
            for j, b in ipairs(row) do
                buttons[i][j] = { text = b[1], callback = function()
                    UIManager:close(dialog)
                    if b[2] then UIManager:nextTick(b[2]) end
                end }
            end
        end
        dialog = ButtonDialog:new{ title = text, title_align = "center", buttons = buttons }
        UIManager:show(dialog)
    end

    -- Back to the book, whatever map or list is open.
    function Whereabouts:keepReading()
        if self.view and self.view.widget then UIManager:close(self.view.widget) end
        self.view = nil
    end

    -- The first map of a book that has no scan: asks once whether to scan it.
    -- Nothing is read or sent here. True when it asked.
    function Whereabouts:offerScan(D)
        if not self:scanToOffer(D) then return false end
        if self:inSetup() then
            self:setupKey()
            return true
        end
        self:noteScanOffered(D)
        self:chooseNext(_("Scan this book for places?\n\nIt runs in the background while you read. You can also start it later from the Whereabouts menu."), {
            { { _("Scan Now"), function() self:guarded("aiScan", "book") end } },
            { { _("Open Map") }, { _("Keep Reading"), function() self:keepReading() end } },
        })
        return true
    end

    -- Auto Scan -------------------------------------------------------------------

    -- In the menu, under More Scans.
    function Whereabouts:autoScanItem()
        return {
            text = _("Auto Scan"),
            help_text = _("Scans a book by itself when you open it for the first time, in the background while you read. It sends the book's text to Google with your own Gemini API key, without asking, and uses your requests. Without Wi-Fi it waits until there is some. Books you have opened before are not scanned."),
            checked_func = function() return self.settings:isTrue("auto_scan") end,
            callback = function()
                self.settings:saveSetting("auto_scan", not self.settings:isTrue("auto_scan"))
                self.settings:flush()
            end,
        }
    end

    -- Notes that the open book is still to be scanned by itself, or no longer is. Not a
    -- part of its map, so other devices never see it.
    -- tried: how many times it was begun and did not end.
    function Whereabouts:setScanDue(due, tried)
        self:getBook()
        local settings = self.book_settings
        if not settings or not due and not settings:isTrue("scan_due") then return end
        settings:saveSetting("scan_due", due or nil)
        settings:saveSetting("scan_tried", due and tried or nil)
        self.book_dirty = true
        self:saveBook()
    end

    -- The book was just opened. KOReader has kept no page of a book that is new to it.
    function Whereabouts:noteNewBook()
        local kept = self.ui.doc_settings
        if not self.settings:isTrue("auto_scan") or not self:chapters():supported()
            or kept and (kept:readSetting("last_xpointer") or kept:readSetting("percent_finished")) then return end
        self:setScanDue(true)
    end

    -- Scans the open book if that is due and nothing stands in the way; else it stays due.
    -- Asks nothing. tries: left, for Wi-Fi that is on but not ready yet.
    function Whereabouts:autoScan(tries)
        if not self.settings:isTrue("auto_scan") or not self.ui.document or self.ai then return end
        local D = self:getBook()
        if not self.book_settings or not self.book_settings:isTrue("scan_due") or self:geminiKey() == "" then return end
        local ok, linked, online = pcall(function()
            local manager = require("ui/network/manager")
            local linked = manager:isConnected()
            return linked, linked and manager:isOnline()
        end)
        if not ok or not linked then return end
        if not online then
            if tries > 1 then UIManager:scheduleIn(3, function() self:guarded("autoScan", tries - 1) end) end
            return
        end
        if not self:getPack(true) then return end
        local n = self:chapters():count()
        local todo, again = self:aiTodo(D, "book", n)
        local done = again or not todo[1] and not self:aiUnchecked(D) or bookdata.list_changed(D, "ai", n)
        D.scan_offered = true
        -- Due until it ends, but one that keeps failing is not tried at every opening.
        local tried = (self.book_settings:readSetting("scan_tried") or 0) + 1
        self:setScanDue(not done and tried < AUTO_TRIES, tried)
        if done then return end
        self:aiStart("book", todo, false, math.max(1, self:aiEstimate(D, todo).high), true)
    end

    -- A scan is done: the reader says where to go. again: scans what was missed, or nil.
    function Whereabouts:scanDone(text, again)
        local rows = { {
            { _("Open Map"), function() if not self.view then self:guarded("openMap") end end },
            { _("Keep Reading"), function() self:keepReading() end },
        } }
        if again then table.insert(rows, 1, { { _("Scan Again"), again } }) end
        self:chooseNext(text, rows)
    end

    -- Scan Offline ---------------------------------------------------------

    -- chapter: only the current one.
    function Whereabouts:offlineScan(chapter)
        if self.ai then return self:scanRunning() end
        local C = self:chapters()
        if not C:supported() then
            info(_("Only EPUB books can be scanned. Show on Map still works."))
            return
        end
        if not self:getPack() then return end
        local D, n = self:getBook(), C:count()
        if not self.book_settings then
            info(_("This book's saved places can't be read, so a scan could not be saved."))
            return
        end
        if bookdata.kind(D) == "invented" then
            info(_("This book is set in a fictional world. The offline place list has only real places."))
            return
        end
        -- Results of versions before 1.0 are not carried on: they were never shown since.
        local fresh = not D.scan.offline or bookdata.list_changed(D, "offline", n)
        local done = fresh and 0 or (bookdata.scan_status(D, n))
        local lines, only = {}, nil
        if chapter then
            local pos, known = self:currentPos()
            if not known then return info(_("Whereabouts could not find the current chapter.")) end
            only = pos.ch
            lines[1] = T(_("Scan %1 offline?"), self:chapterName(only))
        elseif done >= n then lines[1], fresh = _("Scan the whole book offline again?"), true
        elseif done > 0 then lines[1] = T(N_("Scan the %1 chapter left offline?", "Scan the %1 chapters left offline?", n - done), n - done)
        else lines[1] = _("Scan the whole book offline?") end
        lines[2] = _("This looks for names from the map's own place list. It needs no internet and no Gemini key. It misses places that are not on the list, and can mix up places, or people, with the same name.")
        if only then
            local A = D.ai or {}
            if (A.done or {})[only] and not bookdata.refused(D, only) and not bookdata.list_changed(D, "ai", n) then
                lines[3] = _("Gemini has scanned this chapter already: the map keeps showing Gemini's places.")
            end
        elseif bookdata.ai_done(D, n) > 0 then
            lines[3] = _("Chapters Gemini has scanned keep showing Gemini's places.")
        end
        UIManager:show(ConfirmBox:new{
            text = table.concat(lines, "\n\n"),
            ok_text = _("Scan"),
            ok_callback = function()
                UIManager:nextTick(function() self:guarded("offlineStart", fresh, only) end)
            end,
        })
    end

    function Whereabouts:offlineStart(fresh, only)
        local C = self:chapters()
        if self.ai or not C:supported() or not self:getPack() then return end
        local D, n = self:getBook(), C:count()
        if fresh then bookdata.clear_scanned(D) elseif only then bookdata.clear_scanned_chapter(D, only) end
        D.scan.chapters, D.scan.offline = n, true
        self.book_dirty = true
        local run = { D = D, scope = "offline", n = n, next = only or 1, only = only, unsaved = 0 }
        self.ai = run
        self:scanPhase(run, "offline")
        self:aiLater(run, 0.1, "offlineNext")
    end

    -- One chapter: its text, the names in it, and what they mean.
    function Whereabouts:offlineNext(run)
        local D = run.D
        while D.scan.done[run.next] do run.next = run.next + 1 end
        local ch = run.next
        if ch > run.n then return self:offlineFinished(run) end
        if self:selectingText() then return self:aiLater(run, 1, "offlineNext") end
        run.now = { { ch = ch } }
        local C = self:chapters()
        run.extras = run.extras or self:extraChapters(C:page_counts())
        local text = run.extras[ch] and not run.only and "" or C:chapter_text(ch)
        if text == nil then run.unread, text = (run.unread or 0) + 1, "" end
        self:aiSlices(run, function(step)
            local results, found = scan.find(self.matcher, function(n) return self:placesFor(n) end, text, step,
                function(n) return self:featuresFor(n) end)
            return { results = results, info = found }
        end, function(r)
            scan.apply(D, r.results, { ch = ch, base_off = 0, source = "scan", learn = true, info = r.info,
                given = self.given_names, strictness = "normal",
                ctx = rank.context(bookdata.places_of(D, D.mentions)) })
            bookdata.mark_scanned(D, ch, run.n, #text)
            self.book_dirty = true
            if run.only then return self:offlineFinished(run) end
            run.next, run.unsaved = ch + 1, run.unsaved + 1
            if run.unsaved >= SAVE_EVERY then
                run.unsaved = 0
                self:saveBook()
            end
            self:aiLater(run, PAUSE, "offlineNext")
        end)
    end

    function Whereabouts:offlineFinished(run)
        if self:selectingText() then return self:aiLater(run, 1, "offlineFinished") end
        self.ai = nil
        self:closeProgress()
        self:saveBook()
        local at, mentions = self:at(), {}
        for _i, m in ipairs(viewmodel.visible(run.D, { pos = at.pos, guard = false, chapters = at.chapters, offline = true })) do
            if m.source == "scan" and (not run.only or m.ch == run.only) then mentions[#mentions + 1] = m end
        end
        local n = #viewmodel.pins(run.D, mentions)
        local text = T(N_("Offline scan finished: %1 place matched.", "Offline scan finished: %1 places matched.", n), n)
        if n > 0 then
            text = text .. " " .. _("These are matches with the map's place list, not checked by Gemini, so some may be wrong.")
            if at.guard then text = text .. " " .. _("They appear on the map as you read.") end
        end
        if run.unread then
            text = text .. "\n\n" .. T(N_("%1 chapter could not be read.", "%1 chapters could not be read.", run.unread), run.unread)
        end
        self:refreshView()
        self:scanDone(text)
    end
end

return M
