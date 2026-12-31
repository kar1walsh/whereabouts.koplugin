-- Scan Book and Scan This Chapter (a mixin on Whereabouts).
-- Device-only (KOReader UI modules); the flow spec runs it under stand-ins
-- with a fake Gemini client.
--
-- The scan runs behind the reader, with no progress screen: chapters are
-- extracted one at a time as they are needed, curl waits for Gemini on its
-- own, and the checking is done in slices of about a tenth of a second.
-- Everything it does happens in runStep callbacks, which do nothing once
-- self.ai is another scan or nil: that is how Stop and closing the book end it.
-- Nothing is sent before the reader confirms the estimate, and nothing is retried.
-- The key is checked first, in a request of its own: no book text goes out
-- with a key Google refuses.
local ConfirmBox = require("ui/widget/confirmbox")
local InfoMessage = require("ui/widget/infomessage")
local UIManager = require("ui/uimanager")
local logger = require("logger")
local time = require("ui/time")
local T = require("ffi/util").template
local _ = require("gettext")
local N_ = _.ngettext

local ai_apply = require("whereabouts/ai_apply")
local ai_check = require("whereabouts/ai_check")
local ai_chunks = require("whereabouts/ai_chunks")
local ai_http = require("whereabouts/ai_http")
local ai_parse = require("whereabouts/ai_parse")
local ai_prompt = require("whereabouts/ai_prompt")
local bookdata = require("whereabouts/bookdata")
local gazetteer = require("whereabouts/gazetteer")
local pack = require("whereabouts/pack")
local rank = require("whereabouts/rank")
local scan = require("whereabouts/scan")
local matter = require("whereabouts/matter")
local viewmodel = require("whereabouts/viewmodel")

local SLICE = 0.1 -- seconds of work between giving the screen back
local PAUSE = 0.02
local POLL = 1 -- seconds between looks at a running request
-- Seconds after which a request is given up: this long after curl should have stopped itself.
local GRACE = 60
-- Only when Google says that it is busy (HTTP 503): how often the same request is
-- sent again, and the seconds before each time.
local BUSY_TRIES, BUSY_WAIT = 3, { 15, 30, 60 }
-- After a sleep: how often it looks for Wi-Fi, 3 seconds apart, and how many sleeps in a
-- row may cost a request.
local WAKE_TRIES, MAX_SLEPT = 20, 3
local MAX_NAMED = 3 -- chapters named in a message
local REFUSED_TRIES = 2 -- for what Gemini refuses: it is not always of the same mind
local MAX_REFUSED = 4 -- chapters refused in a row: then it is not about one of them
local MAX_EXTRA = 20 -- requests a scan adds for that without asking
-- Pages that show how much text a page of this book holds.
local ENOUGH_PAGES = 8

local GENERIC = _("Whereabouts hit an error. Details are in crash.log.")
local CUT_OFF = _("Gemini's reply was cut off. Nothing from it was used.")

local function info(text)
    UIManager:show(InfoMessage:new{ text = text })
end

local function blank(text)
    return not text:find("%S")
end

-- 23456 -> "23,000": the estimate is only rough.
local function rough(n)
    n = math.floor(n / 1000 + 0.5) * 1000
    if n < 1000 then return _("under 1,000") end
    local s = string.format("%d", n)
    local out
    repeat
        out = s
        s = s:gsub("^(%d+)(%d%d%d)", "%1,%2")
    until s == out
    return out
end

return {
    install = function(Whereabouts)
        -- Starting ------------------------------------------------------------

        -- The chapters a scan of this scope would send, and whether they are
        -- being scanned again. None: only the final check or the maps are left to do.
        function Whereabouts:aiTodo(D, scope, n, ch)
            if scope == "chapter" then return { ch }, false end
            local A, todo = D.ai or {}, {}
            for i = 1, n do
                if not (A.done or {})[i] or (A.redo or {})[i] then todo[#todo + 1] = i end
            end
            local _all, unread = self:mapsToPin(D)
            if todo[1] or self:aiUnchecked(D) or (unread[1] and next(D.places)) then return todo, false end
            for i = 1, n do todo[i] = i end
            return todo, true
        end

        -- Whether places of a scan still wait for the final check.
        function Whereabouts:aiUnchecked(D)
            return (D.ai or {}).checked ~= ai_check.VERSION and ai_check.items(D)[1] ~= nil
        end

        -- What the reader knows chapter ch as. The plugin counts every entry in the
        -- table of contents, title page included, so its own number would mislead.
        function Whereabouts:chapterName(ch)
            local title = (self:chapters():title(ch) or ""):gsub("[ \t-\r]+", " "):gsub("^ ", ""):gsub(" $", "")
            if title == "" then return T(_("part %1 of the book"), ch) end
            if title:find("^%d+%.?$") or title:find("^[IVXLC]+%.?$") then
                return T(_("chapter %1"), (title:gsub("%.$", "")))
            end
            return "“" .. title .. "”"
        end

        -- The chapters Scan Book passes over, see matter. pages: from page_counts.
        function Whereabouts:extraChapters(pages)
            local C = self:chapters()
            return matter.extras(C:count(), function(ch) return C:title(ch) end, pages)
        end

        -- A rough count of requests for the chapters in todo. When too little of the
        -- book has been measured, a chapter is read to see how much text a page holds:
        -- the current one, or when that is short (a cover, a closing note), the shortest
        -- that is not. Nothing is sent.
        function Whereabouts:aiEstimate(D, todo)
            local C = self:chapters()
            local n, lengths = C:count(), {}
            for _i, from in ipairs({ D.scan, D.ai or {} }) do
                if from.chapters == n then
                    for ch, len in pairs(from.lengths or {}) do lengths[ch] = len end
                end
            end
            local pages, measured = C:page_counts(), 0
            for ch in pairs(lengths) do measured = measured + (pages[ch] or 0) end
            local one = #todo == 1 and todo[1]
            local extras = self:extraChapters(pages)
            if not one then
                local story = {}
                for _i, ch in ipairs(todo) do
                    if not extras[ch] then story[#story + 1] = ch end
                end
                todo = story
            end
            if (measured < ENOUGH_PAGES or (one and not lengths[one])) and not self:selectingText() then
                local pos, known = self:currentPos()
                local ch = one or known and pos.ch
                if ch and not one and extras[ch] then ch = nil end
                -- A closing note of a few lines to the page says little about the book:
                -- half as long as most chapters will do.
                local sizes = {}
                for _i, i in ipairs(todo) do
                    if (pages[i] or 0) >= ENOUGH_PAGES then sizes[#sizes + 1] = pages[i] end
                end
                table.sort(sizes)
                local usual = math.max(ENOUGH_PAGES, (sizes[math.ceil(#sizes / 2)] or 0) / 2)
                if not one and (not ch or (pages[ch] or 0) < usual) then
                    ch = nil
                    for _i, i in ipairs(todo) do
                        local p, best = pages[i] or 0, ch and pages[ch] or 0
                        local better
                        if best >= usual then better = p >= usual and p < best else better = p > best end
                        if better then ch = i end
                    end
                end
                if ch and (one or (pages[ch] or 0) >= 3) then
                    local ok, text = pcall(C.chapter_text, C, ch)
                    if ok and type(text) == "string" then lengths[ch] = #text end
                end
            end
            return ai_chunks.estimate({ chapters = todo, lengths = lengths, pages = pages })
        end

        -- Only one scan runs at a time: shows how far it is.
        function Whereabouts:scanRunning() self:showProgress() end

        -- wanted: the chapter, when it is not the current one.
        function Whereabouts:aiScan(scope, wanted)
            if self.ai then return self:scanRunning() end
            local C = self:chapters()
            if not C:supported() then
                info(_("Only EPUB books can be scanned. Show on Map still works."))
                return
            end
            if self:geminiKey() == "" then
                -- Without a map either, the setup begins with that.
                if self:inSetup() and not self:getPack(true) then return self:getPack() end
                UIManager:show(ConfirmBox:new{
                    text = _("Scanning needs your own Gemini API key, from Google AI Studio. Show on Map works without one."),
                    ok_text = _("Enter Key"),
                    ok_callback = function()
                        UIManager:nextTick(function()
                            self:askGeminiKey(nil, function() self:guarded("aiScan", scope, wanted) end)
                        end)
                    end,
                })
                return
            end
            if not self:getPack() then return end
            local D, n = self:getBook(), C:count()
            if not self.book_settings then -- see bookProblem
                local _dir, file = self:bookFile()
                info(T(_("Nothing was sent: this book's saved places can't be read. To start again, close the book, then rename or delete:\n\n%1"),
                    file or "whereabouts.lua"))
                return
            end
            if bookdata.list_changed(D, "ai", n) then
                if not bookdata.ai_any(D) then
                    bookdata.reset_ai(D)
                else
                    UIManager:show(ConfirmBox:new{
                        text = _("This book's chapter list has changed since its last scan. Replace the old results? Places you chose or added are kept."),
                        ok_text = _("Scan Again"),
                        ok_callback = function()
                            bookdata.reset_ai(D)
                            self.book_dirty = true
                            self:saveBook()
                            self:refreshView()
                            UIManager:nextTick(function() self:guarded("aiScan", scope, wanted) end)
                        end,
                    })
                    return
                end
            end
            local ch
            if scope == "chapter" and wanted then
                ch = wanted
            elseif scope == "chapter" then
                local pos, known = self:currentPos()
                if not known then
                    info(_("Whereabouts could not find the current chapter."))
                    return
                end
                ch = pos.ch
            end
            local todo, again = self:aiTodo(D, scope, n, ch)
            local maps, unpinned = self:mapsToPin(D)
            if not todo[1] then
                local unchecked = self:aiUnchecked(D)
                local left = unchecked and unpinned[1] and _("Gemini still has to check the places found and pin them on the book's maps.")
                    or unchecked and _("Gemini still has to check the places found.")
                    or _("Gemini still has to pin the places found on the book's maps.")
                local sends = (unchecked and 1 or 0) + #unpinned
                UIManager:show(ConfirmBox:new{
                    text = _("Finish the scan?") .. "\n\n" .. left .. "\n\n" .. T(N_("%1 request.", "%1 requests.", sends), sends),
                    ok_text = _("Finish"),
                    ok_callback = function()
                        UIManager:nextTick(function()
                            if unchecked then self:guarded("aiStart", scope, todo, false, 0) else self:guarded("readMapLabels") end
                        end)
                    end,
                })
                return
            end
            local est = self:aiEstimate(D, todo)
            local last = scope == "book" and 1 or 0 -- the final check
            local lines = {}
            if scope == "chapter" then
                lines[1] = T(_("Scan %1?"), self:chapterName(ch))
            elseif again then
                lines[1] = _("Scan the whole book again? Places you chose, added or removed are kept.")
            elseif #todo < n then
                lines[1] = T(N_("Scan the %1 chapter left?", "Scan the %1 chapters left?", #todo), #todo)
            else
                lines[1] = _("Scan the whole book?")
            end
            local high = math.max(1, est.high)
            -- Every map is read again when there are new places.
            local low, top = math.max(1, est.low) + last + #unpinned, high + last + #maps
            local range = low < top and T(_("%1 to %2 requests"), low, top)
                or (top == 1 and _("1 request") or T(_("%1 requests"), top))
            lines[2] = T(_("About %1."), range) .. " " .. _("It runs in the background while you read.")
            UIManager:show(ConfirmBox:new{
                text = table.concat(lines, "\n\n"),
                ok_text = _("Scan"),
                ok_callback = function()
                    UIManager:nextTick(function() self:guarded("aiStart", scope, todo, again, high) end)
                end,
            })
        end

        -- In the background, without a word until it has finished or failed: the menu shows how far it is, and tapping it
        -- there opens the progress screen. auto: by itself (Auto Scan).
        function Whereabouts:aiStart(scope, todo, again, max, auto)
            if self.ai or not self:chapters():supported() then return end
            local ok, waits, connected = pcall(function()
                local manager = require("ui/network/manager")
                local linked = manager:isConnected()
                -- May ask to turn Wi-Fi on, and then starts the scan itself.
                return manager:willRerunWhenOnline(function()
                    self:guarded("aiStart", scope, todo, again, max)
                end), linked
            end)
            if ok and waits then
                -- On Wi-Fi without internet, KOReader does not call back.
                if connected then
                    info(_("Wi-Fi is on, but there is no internet connection yet. Nothing was sent. Try again in a moment."))
                end
                return
            end
            local D = self:getBook()
            local A = ai_apply.layer(D)
            A.chapters = self:chapters():count()
            self.book_dirty = true
            -- fresh: no answer has come yet, so what an earlier scan found still stands.
            local run = { D = D, scope = scope, todo = todo, next = 1, max = max, sent = 0, fresh = true,
                rescan = again, saved = {},
                parts = {}, size = 0, queue = {}, client = self:geminiClient(), had = {} }
            for _k, p in pairs(D.places) do run.had[p] = true end
            self.ai = run
            self:scanPhase(run, "key")
            self:aiLater(run, 0.1, "aiCheckKey")
            run.auto = auto
        end

        -- Replaced by the specs.
        function Whereabouts:geminiClient()
            return ai_http.new()
        end

        -- Running -------------------------------------------------------------

        -- Runs fn() as a part of this scan; an error ends the scan, not KOReader.
        function Whereabouts:aiProtect(run, fn)
            if self.ai ~= run then return end
            local ok, err = xpcall(fn, function(e) return { e = e, trace = debug.traceback(tostring(e), 2) } end)
            if ok then return end
            logger.warn("Whereabouts: AI scan failed:", self:withoutKey(err.trace))
            self:aiStop(run, gazetteer.is_db_error(err.e) and _(pack.MESSAGES.incompatible) or GENERIC, true)
        end

        function Whereabouts:aiLater(run, seconds, method, ...)
            local n, args = select("#", ...), { ... }
            UIManager:scheduleIn(seconds, function()
                self:aiProtect(run, function() self[method](self, run, unpack(args, 1, n)) end)
            end)
        end

        -- Runs work(step) in slices, then done(result). A scan that ended
        -- meanwhile is simply never carried on, so nothing is half applied.
        function Whereabouts:aiSlices(run, work, done)
            local began
            local slice = time.s(self.scan_slice or SLICE)
            local co = coroutine.create(function()
                return work(function()
                    if time.since(began) >= slice then coroutine.yield() end
                end)
            end)
            local function go()
                self:aiProtect(run, function()
                    began = time.now()
                    local ok, result = coroutine.resume(co)
                    if not ok then error(result, 0) end
                    if coroutine.status(co) == "dead" then return done(result) end
                    UIManager:scheduleIn(PAUSE, go)
                end)
            end
            go()
        end

        function Whereabouts:aiCheckKey(run)
            run.again = function() self:aiCheckKey(run) end
            if self:aiHeld(run) then return end
            self:scanPhase(run, "key")
            local job, err = run.client:check(self:geminiKey(), self:geminiModel())
            if not job then return self:aiStop(run, err, true) end
            self:aiAwait(run, job, "aiFill")
        end

        -- The first answer of a scan: only from here on is an earlier scan of these chapters
        -- out of date. Before it, a scan that fails leaves the book as complete as it was.
        function Whereabouts:aiAnswered(run)
            if not run.fresh then return end
            run.fresh = nil
            local A = ai_apply.layer(run.D)
            if run.scope == "book" then A.checked = nil end
            if run.rescan then
                for _i, ch in ipairs(run.todo) do
                    if not run.saved[ch] then A.redo[ch] = true end
                end
                for _i, m in ipairs(bookdata.maps(run.D)) do m.read = false end
            end
        end

        -- Waits for a request, keeping the device awake; then calls method with its result.
        function Whereabouts:aiAwait(run, job, method, ...)
            run.job, run.deadline = job, os.time() + (job.seconds or 180) + GRACE
            UIManager:preventStandby()
            run.awake = true
            -- KOReader's Auto Suspend asks this, not the above.
            local ok, share = pcall(require, "pluginshare")
            if ok and type(share) == "table" and not share.pause_auto_suspend then
                share.pause_auto_suspend, run.share = true, share
            end
            self:aiLater(run, job.poll_seconds or POLL, "aiPoll", job, method, ...)
        end

        -- Lets the device sleep again.
        local function rest(run)
            if run.awake then
                run.awake = nil
                UIManager:allowStandby()
            end
            if run.share then run.share.pause_auto_suspend, run.share = nil, nil end
        end

        -- Sleep ---------------------------------------------------------------

        -- The connection does not live through a sleep: the request is given up, and sent
        -- again (run.again) when the device is awake and has Wi-Fi.
        function Whereabouts:onSuspend()
            local run = self.ai
            if not run or run.scope == "offline" then return end
            run.asleep = true
            if run.job then
                pcall(run.client.cancel, run.client, run.job)
                run.job, run.waiting = nil, true
                run.slept = (run.slept or 0) + 1
            end
            rest(run)
        end

        function Whereabouts:onResume()
            local run = self.ai
            if run and run.asleep and not run.waking then
                run.waking = true
                self:aiLater(run, 3, "aiWake", WAKE_TRIES)
            end
        end

        -- Whether nothing may be sent now; run.again is then called after the sleep.
        function Whereabouts:aiHeld(run)
            if run.asleep then run.waiting = true end
            return run.asleep
        end

        function Whereabouts:aiWake(run, tries)
            local ok, online = pcall(function()
                local manager = require("ui/network/manager")
                return manager:isConnected() and manager:isOnline()
            end)
            if ok and not online then
                if tries > 1 then return self:aiLater(run, 3, "aiWake", tries - 1) end
                return self:aiStop(run, _("The device went to sleep, and Wi-Fi did not come back."), true)
            end
            run.asleep, run.waking = nil, nil
            if (run.slept or 0) > MAX_SLEPT then
                return self:aiStop(run, _("The device kept going to sleep before Gemini could answer."), true)
            end
            if run.waiting then
                run.waiting = nil
                run.again()
            end
        end

        -- Extracting text clears a selection, so a scan waits for it to end.
        function Whereabouts:selectingText()
            local hl = self.ui and self.ui.highlight
            return hl ~= nil and (hl.hold_pos or hl.selected_text or hl.select_mode) and true or false
        end

        -- Adds chapters to the request until the next one does not fit (it
        -- then waits in run.held), one chapter per turn.
        function Whereabouts:aiFill(run)
            if run.phase ~= "reading" then self:scanPhase(run, "reading") end
            if run.queue[1] then return self:aiFind(run, table.remove(run.queue, 1)) end
            local held = run.held
            if not held then
                local ch = run.todo[run.next]
                if not ch then
                    if run.parts[1] then return self:aiSendParts(run) end
                    return self:aiKnown(run)
                end
                if self:selectingText() then return self:aiLater(run, 1, "aiFill") end
                local C = self:chapters()
                -- Notes, an index and the like hold no story, and their names are many.
                run.extras = run.extras or self:extraChapters(C:page_counts())
                local text = run.scope == "book" and run.extras[ch] and "" or C:chapter_text(ch)
                if text == nil and run.scope == "book" then
                    -- The rest of the book need not wait for it.
                    run.unread = (run.unread or 0) + 1
                    run.next = run.next + 1
                    return self:aiLater(run, PAUSE, "aiFill")
                elseif text == nil then
                    return self:aiStop(run, T(_("Whereabouts could not read the text of %1."), self:chapterName(ch)), true)
                end
                run.next = run.next + 1
                ai_apply.layer(run.D).lengths[ch] = #text
                held = { ch = ch, off = 0, text = text }
                run.held = held
            end
            local size = #held.text
            if size > ai_chunks.MAX_CHARS then
                if run.parts[1] then return self:aiSendParts(run) end
                run.held = nil
                local pieces = ai_chunks.split(held.text, ai_chunks.MAX_CHARS)
                local waiting = ai_apply.layer(run.D).partial[held.ch]
                -- A long chapter stopped half way carries on where it was.
                local from = waiting and waiting.parts == #pieces and waiting.parts_done or 0
                for i = from + 1, #pieces do
                    run.queue[#run.queue + 1] = { { ch = held.ch, off = pieces[i].off, text = pieces[i].text,
                        part = i, parts = #pieces } }
                end
            elseif not run.parts[1] or ai_chunks.joins(run.parts[#run.parts].ch, run.size, held.ch, size) then
                run.parts[#run.parts + 1], run.held = held, nil
                run.size = run.size + size
            else
                return self:aiSendParts(run)
            end
            self:aiLater(run, PAUSE, "aiFill")
        end

        function Whereabouts:aiSendParts(run)
            local parts = run.parts
            run.parts, run.size = {}, 0
            self:aiFind(run, parts)
        end

        -- "Dodge" may be Dodge City: adds such towns to what a name may mean.
        function Whereabouts:addCities(result)
            local have = {}
            for _i, r in ipairs(result.rows) do have[r.id] = true end
            for _i, r in ipairs(self.gaz:lookup_city(result.norm)) do
                if not have[r.id] then result.rows[#result.rows + 1] = r end
            end
        end

        -- Finds the candidate names in the parts, builds the prompt and sends it.
        function Whereabouts:aiFind(run, parts)
            local with_text = {}
            for _i, p in ipairs(parts) do
                if not blank(p.text) then with_text[#with_text + 1] = p end
            end
            if not with_text[1] then -- pictures or empty pages only: nothing to ask
                return self:aiApply(run, parts, {}, { book = {}, records = {} })
            end
            if run.sent >= run.max then return self:aiAskMore(run, parts) end
            self:scanPhase(run, "reading", with_text)
            local D = run.D
            self:aiSlices(run, function(step)
                local results = {}
                for _i, p in ipairs(with_text) do
                    local found = scan.find(self.matcher, function(n) return self:placesFor(n) end, p.text, step,
                        function(n) return self:featuresFor(n) end)
                    for _j, r in ipairs(scan.longer(found, p.text, function(n) return self.gaz:lookup_start(n) end,
                        self.pack.fold.fold, step)) do found[#found + 1] = r end
                    for _j, r in ipairs(found) do
                        if r.single then self:addCities(r) end
                        results[#results + 1] = { norm = r.norm, text = r.text, rows = r.rows, ch = p.ch,
                            start = r.start, cue = r.cue, in_name = r.in_name }
                    end
                end
                local confirmed = viewmodel.visible(D, { pos = { ch = 0, off = 0 }, guard = false })
                local ctx = rank.context(bookdata.places_of(D, confirmed))
                -- Before anything is confirmed, the countries and states the text names.
                if ctx.n == 0 then
                    local main, weights, total = scan.main_countries(D, results)
                    if main then ctx.main, ctx.countries, ctx.n = main, weights, total end
                end
                local candidates, options = ai_prompt.candidates(results, D.edits.removed, ctx)
                local kind = D.kind_source and bookdata.kind(D) or nil
                -- A fictional world has no use for the real world's places of the same names.
                if kind == "invented" then candidates, options = {}, {} end
                local args = self:aiBook(run)
                args.kind = kind
                args.candidates, args.parts = candidates, {}
                for i, p in ipairs(with_text) do
                    args.parts[i] = { ch = p.ch, title = self:chapters():title(p.ch), text = p.text }
                end
                return { prompt = ai_prompt.build(args), options = options, candidates = candidates }
            end, function(ready)
                self:aiSend(run, parts, ready)
            end)
        end

        -- What every prompt says about the book.
        function Whereabouts:aiBook(run)
            local args, props = ai_apply.context(run.D), self.ui.doc_props or {}
            args.title, args.author = props.display_title or props.title, props.authors
            return args
        end

        -- The scan needs more requests than the reader agreed to.
        function Whereabouts:aiAskMore(run, parts)
            local rest = {}
            for i = run.next, #run.todo do rest[#rest + 1] = run.todo[i] end
            local more = 1 + #run.queue + (run.held and 1 or 0) + self:aiEstimate(run.D, rest).high
                + (run.extra and MAX_EXTRA or 0) -- more may be refused
            UIManager:show(ConfirmBox:new{
                text = T(_("The scan has used its %1 requests and is not finished. Send up to %2 more?"),
                    run.sent, more + (run.scope == "book" and 1 or 0)),
                ok_text = _("Carry on"),
                cancel_text = _("Stop"),
                dismissable = false,
                ok_callback = function()
                    run.max = run.sent + more
                    self:aiLater(run, PAUSE, "aiFind", parts)
                end,
                cancel_callback = function() self:aiStop(run, _("Scan stopped."), true) end,
            })
        end

        function Whereabouts:aiSend(run, parts, ready)
            run.again = function() self:aiSend(run, parts, ready) end
            if self:aiHeld(run) then return end
            self:scanPhase(run, "asking")
            local job, err = run.client:start(self:geminiKey(), self:geminiModel(), ready.prompt)
            if not job then return self:aiStop(run, err, true) end
            run.sent = run.sent + 1
            self:aiAwait(run, job, "aiReply", parts, ready)
        end

        -- job: when it is no longer the one waited for, it was given up (onSuspend).
        function Whereabouts:aiPoll(run, job, method, ...)
            if run.job ~= job then return end
            local result = run.client:poll(run.job)
            if not result then
                if os.time() > run.deadline then
                    return self:aiStop(run, _("Gemini did not answer in time."), true)
                end
                return self:aiLater(run, run.job.poll_seconds or POLL, "aiPoll", job, method, ...)
            end
            run.job, run.slept = nil, nil
            -- Every request, also one that went well: Google's daily limits are per model.
            local what = ({ aiReply = "chapters", aiChecked = "final check", aiMapRead = "book's map" })[method]
            if what then
                logger.info("Whereabouts: Gemini request:", method == "aiReply" and self:geminiModel() or self:checkModel(),
                    what, result.ok and "answered" or "failed " .. tostring(result.http_status or ""))
            end
            if not result.ok then
                logger.warn("Whereabouts: request failed:", (self:withoutKey(result.detail or result.error):gsub("[%z\1-\31\127-\255]", " ")))
                if result.http_status == 503 then return self:aiBusy(run, method, result) end
            end
            rest(run)
            if not result.ok then
                if not result.refused or method == "aiReply" and run.scope ~= "book" then
                    local whole = result.refused and run.scope == "chapter" and _("Gemini would not read this chapter.")
                    return self:aiStop(run, whole or result.error, true, result.google)
                end
            end
            run.busy = nil
            self[method](self, run, result, ...)
        end

        -- Google is busy: waits, still awake, and sends the same request again.
        -- The progress screen, when that is open, says so in Google's own words.
        function Whereabouts:aiBusy(run, method, result)
            if method ~= "aiFill" then run.sent = run.sent - 1 end -- nothing came of it
            run.busy = (run.busy or 0) + 1
            if run.busy > BUSY_TRIES then
                rest(run)
                return self:aiStop(run, result.error .. "\n\n" .. T(_("Tried %1 more times."), BUSY_TRIES), true, true)
            end
            self:scanPhase(run, "busy")
            local wait = BUSY_WAIT[run.busy]
            run.said, run.retry_at = result.error, os.time() + wait
            if self.progress then self:showProgress() end
            self:aiLater(run, wait, "aiAgain")
        end

        function Whereabouts:aiAgain(run)
            rest(run)
            run.again()
        end

        -- The other parts of these chapters are not sent.
        local function drop_rest(run, parts)
            local chs, keep = {}, {}
            for _i, p in ipairs(parts) do chs[p.ch] = true end
            for _i, group in ipairs(run.queue) do
                if not chs[group[1].ch] then keep[#keep + 1] = group end
            end
            run.queue = keep
        end

        -- Gemini would not read these parts. The book need not wait for them, nor stay
        -- incomplete for ever: what it refuses twice is passed over. The reader can still
        -- ask for the chapter by itself.
        function Whereabouts:aiRefused(run, parts)
            run.bad = 0
            local texts, empty = {}, {}
            for _i, p in ipairs(parts) do
                p.refused = (p.refused or 0) + 1
                table.insert(blank(p.text) and empty or texts, p)
            end
            -- Sent again, before the rest; past MAX_EXTRA the reader is asked first.
            local function again(group)
                table.insert(run.queue, 1, group)
                if (run.extra or 0) < MAX_EXTRA then run.extra, run.max = (run.extra or 0) + 1, run.max + 1 end
            end
            local p = texts[1]
            if #texts > 1 or p.refused < REFUSED_TRIES then
                -- Only one of them may be the cause: in halves, until that one is alone.
                local first, second = {}, {}
                for i, t in ipairs(texts) do table.insert(i <= math.ceil(#texts / 2) and first or second, t) end
                if second[1] then again(second) end
                again(first)
                if empty[1] then table.insert(run.queue, 1, empty) end -- nothing to ask about
                return self:aiLater(run, PAUSE, "aiFill")
            end
            if empty[1] then table.insert(run.queue, 1, empty) end
            run.streak = run.streak or { n = 0 }
            if not run.streak[p.ch] then run.streak[p.ch], run.streak.n = true, run.streak.n + 1 end
            if run.streak.n >= MAX_REFUSED then
                return self:aiStop(run, T(_("Gemini refused %1 chapters in a row, so the scan stopped."), MAX_REFUSED), true)
            end
            local A = ai_apply.layer(run.D)
            if A.done[p.ch] then
                -- What an earlier scan has of it stands.
                A.redo[p.ch], A.partial[p.ch], run.saved[p.ch] = nil, nil, true
                self.book_dirty = true
                drop_rest(run, texts)
                return self:aiLater(run, PAUSE, "aiFill")
            end
            p.passed = true
            self:aiApply(run, texts, {}, { book = {}, records = {} })
        end

        -- What Gemini would not read gets the places the rest of the book has
        -- established, one chapter a turn. Then on to the final check.
        function Whereabouts:aiKnown(run, chs)
            if self:selectingText() then return self:aiLater(run, 1, "aiKnown", chs) end
            if not chs then
                chs = {}
                for ch in pairs(ai_apply.layer(run.D).passed or {}) do chs[#chs + 1] = ch end
                table.sort(chs)
            end
            local ch = table.remove(chs)
            if not ch then
                if run.scope == "book" then return self:aiCheckPlaces(run) end
                return self:aiFinished(run)
            end
            local C = self:chapters()
            local text = C:chapter_text(ch)
            if text then
                ai_apply.known_names(run.D, ch, text, viewmodel.visible(run.D,
                    { pos = { ch = 0, off = 0 }, guard = false, chapters = C:count() }), {
                    lookup = function(n) return self.gaz:lookup(n) end, fold = self.pack.fold.fold, given = self.given_names })
                self.book_dirty = true
            end
            self:aiLater(run, PAUSE, "aiKnown", chs)
        end

        function Whereabouts:aiReply(run, result, parts, ready)
            if not result.ok then return self:aiRefused(run, parts) end
            local chapters = {}
            for _i, p in ipairs(parts) do chapters[p.ch] = true end
            local reply, err, cut = ai_parse.parse(result.text, { options = ready.options, chapters = chapters }, result.partial)
            if not reply or reply.finished then
                logger.warn("Whereabouts: Gemini reply cut off or unreadable,", ai_parse.shape(result.text))
            end
            if reply and reply.finished and #parts == 1 then
                reply.finished[parts[1].ch] = ai_apply.covers(reply, parts[1].ch, ready.candidates, self.pack.fold.fold) or nil
            end
            if reply and reply.finished and not next(reply.finished) then reply, cut = nil, true end
            if reply and (not reply.finished or #parts == 1) then
                run.bad, run.streak = 0, nil
            elseif run.scope ~= "book" then
                return self:aiStop(run, cut == false and _(err) or CUT_OFF, true)
            elseif result.refused then -- it broke off there
                return self:aiRefused(run, parts)
            else
                -- The other parts of a long chapter are no use without this one.
                drop_rest(run, parts)
                -- The rest of the book need not wait: the chapters it finished
                -- are used, and the others stay to be scanned. Nothing is sent
                -- again. A reply with nothing in it ends the scan when it is the
                -- second in a row, or the last.
                local usable = {}
                for _i, p in ipairs(parts) do
                    if reply and reply.finished[p.ch] then usable[#usable + 1] = p end
                end
                run.bad = reply and 0 or (run.bad or 0) + 1
                local more = run.queue[1] or run.held or run.todo[run.next]
                if run.bad >= 2 or (run.bad == 1 and not more) then return self:aiStop(run, cut and CUT_OFF or _(err), true) end
                run.unanswered = (run.unanswered or 0) + #parts - #usable
                if not reply then return self:aiLater(run, PAUSE, "aiFill") end
                parts = usable
            end
            self:aiAnswered(run)
            self:aiApply(run, parts, ready.options, reply, ready.candidates)
        end

        function Whereabouts:aiApply(run, parts, options, reply, candidates)
            self:scanPhase(run, "saving")
            self:aiSlices(run, function(step)
                local ignored = {}
                for _i, norm in ipairs(self.settings:readSetting("ignore_added") or {}) do ignored[norm] = true end
                local summary, err = ai_apply.receive(run.D, reply, {
                    parts = parts, options = options, candidates = candidates, n_chapters = self:chapters():count(),
                    lookup = function(n) return self.gaz:lookup(n) end,
                    fold = self.pack.fold.fold, step = step, ignored = ignored, given = self.given_names,
                })
                return summary or { err = err }
            end, function(summary)
                if summary.err then
                    logger.warn("Whereabouts: AI results refused:", summary.err)
                    return self:aiStop(run, GENERIC, true)
                end
                for _i, p in ipairs(parts) do run.saved[p.ch] = true end
                run.unused = (run.unused or 0) + summary.unsupported
                run.unanswered = (run.unanswered or 0) + (summary.unanswered or 0)
                -- A new place: it is not pinned on any of the book's maps yet.
                for _k, p in pairs(run.D.places) do
                    if not run.had[p] then
                        for _i, m in ipairs(bookdata.maps(run.D)) do m.read = false end
                        break
                    end
                end
                self.book_dirty = true
                self:saveBook()
                if self.view and self.view.kind == "book" then self:refreshView() end
                collectgarbage() -- a Kindle has little memory to spare
                self:aiLater(run, PAUSE, "aiFill")
            end)
        end

        -- The final check: see ai_check. The places are saved already, so when it
        -- fails nothing is lost and the reader can ask for it again.
        function Whereabouts:aiCheckPlaces(run)
            self:scanPhase(run, "checking")
            run.again = function() self:aiCheckPlaces(run) end
            if self:aiHeld(run) then return end
            local items = ai_check.items(run.D)
            if not items[1] then return self:aiFinished(run) end
            run.checking = true
            local args = self:aiBook(run)
            -- Refused with the passages: the names and pins alone.
            if run.bare then
                for _i, item in ipairs(items) do item.quotes = {} end
            end
            args.items = items
            local job, err = run.client:start(self:geminiKey(), self:checkModel(), ai_check.prompt(args), "low")
            if not job then return self:aiStop(run, err, true) end
            run.sent = run.sent + 1
            self:aiAwait(run, job, "aiChecked", items)
        end

        function Whereabouts:aiChecked(run, result, items)
            if result.refused then
                if not run.bare then
                    run.bare = true
                    return self:aiLater(run, PAUSE, "aiCheckPlaces")
                end
                -- The places stand as the chapters gave them, and what an earlier check took off stays off.
                run.check_refused = true
                ai_apply.layer(run.D).checked = ai_check.VERSION
                self.book_dirty = true
                return self:aiFinished(run)
            end
            local refused, capitals, wrong
            if not result.partial then refused, capitals, wrong = ai_check.parse(result.text, items) end
            if not refused then
                logger.warn("Whereabouts: final check unreadable,", ai_parse.shape(result.text))
                return self:aiStop(run, _("Gemini's final check could not be used."), true)
            end
            self:aiAnswered(run)
            local A = ai_apply.layer(run.D)
            A.not_places, A.capitals, A.checked = refused, capitals, ai_check.VERSION
            -- Only an improvement: without it the wrong pins are off the map all the same.
            local ctx = { fold = self.pack.fold.fold, lookup = function(n) return self.gaz:lookup(n) end }
            local ok, err = pcall(function()
                ai_apply.keep_where_the_book_says(run.D, wrong, refused, ctx)
                ai_check.rehome(run.D, wrong, refused, ctx)
            end)
            if not ok then logger.warn("Whereabouts: wrong pins not moved:", err) end
            self.book_dirty = true
            self:aiFinished(run)
        end

        -- Ending --------------------------------------------------------------

        -- The key never reaches a message or the log, even inside Google's own words.
        function Whereabouts:withoutKey(text)
            local key = self:geminiKey()
            if key == "" then return tostring(text) end
            return (tostring(text):gsub(key:gsub("%p", "%%%0"), "(key)"))
        end

        -- Ends the scan: cancels its request, keeps finished chapters. text:
        -- what to tell the reader (nil: nothing). resume: also say how to carry on.
        -- google: text is Google's own, left as it is and set apart from ours.
        function Whereabouts:aiStop(run, text, resume, google)
            if not run or self.ai ~= run then return end
            self.ai = nil
            if run.auto and run.by_reader then self:guarded("setScanDue", false) end
            self:closeProgress()
            if run.job then pcall(run.client.cancel, run.client, run.job) end
            rest(run)
            self:saveBook()
            if not text then return end
            text = self:withoutKey(text)
            -- A connection error ends with the connection's own words, without a full stop.
            if not google and not text:find("[%.%?!]%s*$") then text = text .. "." end
            if not resume then return info(text) end
            if run.by_reader then return info(self:notComplete(run, text)) end
            self:chooseNext(self:notComplete(run) .. "\n\n" .. text .. self:leftToDo(run),
                { { { _("Close") }, { _("Scan Again"), self:scanAgain(run) } } })
        end

        -- The first line when a scan ended too early: how much of it is done.
        -- stopped: the reader ended it, in these words.
        function Whereabouts:notComplete(run, stopped)
            if run.rescan and run.fresh then
                return (stopped or _("The new scan did not finish.")) .. " " .. _("The places found before are kept.")
            end
            local n, percent = self:chapters():count(), 0
            if run.scope == "offline" then percent = self:offlinePercent(run.D, n) else percent = self:scanPercent(run.D, n) end
            if run.scope == "chapter" or run.only or (run.scope == "labels" and percent == 0) then
                return stopped or _("Scan not complete.")
            end
            if stopped then return stopped .. " " .. T(_("%1% done."), percent) end
            return T(_("Scan not complete: %1% done."), percent)
        end

        function Whereabouts:leftToDo(run)
            if run.scope == "labels" then return "\n\n" .. _("The places found are not pinned on the book's maps yet.") end
            if run.checking then return "\n\n" .. _("Gemini has not checked the places found yet.") end
            return ""
        end

        -- Carries on where run ended.
        function Whereabouts:scanAgain(run)
            return function()
                if run.scope == "labels" then 
                    if run.retry then return run.retry() end
                    return self:guarded("readMapLabels")
                end
                if run.scope == "offline" then return self:guarded("offlineScan", run.only ~= nil) end
                self:guarded("aiScan", run.scope, run.scope == "chapter" and run.todo[1] or nil)
            end
        end

        -- The chapters Gemini would not read, also in earlier scans, and what to do about them.
        function Whereabouts:notRead(D)
            local chs, names = {}, {}
            for ch in pairs(ai_apply.layer(D).passed or {}) do chs[#chs + 1] = ch end
            if not chs[1] then return "" end
            table.sort(chs)
            for i = 1, math.min(#chs, MAX_NAMED) do names[i] = self:chapterName(chs[i]) end
            local list, more, text = table.concat(names, ", "), #chs - #names, nil
            if more > 0 then list = T(_("%1 and %2 more"), list, more) end
            if #chs > 1 then text = T(_("Gemini would not read %1 chapters in full: %2."), #chs, list)
            elseif bookdata.refused_share(D, chs[1]) < 1 then text = T(_("Gemini would not read all of %1."), list)
            else text = T(_("Gemini would not read %1."), list) end
            return "\n\n" .. text .. " " .. _("Only places known from the rest of the book are shown there.") .. " "
                .. (#chs > 1 and _("To try one again, open it and choose Scan Chapter.")
                    or _("To try again, open that chapter and choose Scan Chapter."))
        end

        function Whereabouts:aiFinished(run)
            -- Finding the reading position would clear a selection too.
            if self:selectingText() then return self:aiLater(run, 1, "aiFinished") end
            local watched = self.progress ~= nil
            self.ai = nil
            if run.scope == "book" then self:guarded("setScanDue", false) end
            self:closeProgress()
            self:saveBook()
            -- Every place found, also those the spoiler guard still hides.
            local at = self:at()
            local mentions = {}
            for _i, m in ipairs(viewmodel.visible(run.D, { pos = at.pos, guard = false, chapters = at.chapters })) do
                if run.scope == "book" or m.ch == run.todo[1] then mentions[#mentions + 1] = m end
            end
            local n = #viewmodel.pins(run.D, mentions)
            local missed = (run.unanswered or 0) + (run.unread or 0)
            -- Said at the very end: pinning the places adds to what is done.
            local function report()
                if missed == 0 then
                    local text = T(N_("Scan finished: %1 place.", "Scan finished: %1 places.", n), n)
                    if at.guard and n > 0 then text = text .. " " .. _("They appear on the map as you read.") end
                    if run.scope == "book" then text = text .. self:notRead(run.D) end
                    if run.check_refused then
                        text = text .. "\n\n" .. _("Gemini would not do its final check, so a few places may be wrong.")
                    end
                    return text
                end
                local text = self:notComplete(run) .. "\n\n" .. (run.scope == "book"
                    and T(N_("%1 chapter could not be scanned.", "%1 chapters could not be scanned.", missed), missed)
                    or _("Gemini gave no answer for this chapter."))
                if n > 0 then text = text .. " " .. T(N_("%1 place found so far.", "%1 places found so far.", n), n) end
                return text
            end
            self:refreshView()
            local again = missed > 0 and self:scanAgain(run) or nil
            -- The last step: the places go on the book's own maps. A fictional
            -- world without one: its map is offered, once.
            if self:pinPlaces(report, again) then
                if watched then self:showProgress() end
                return
            end
            if run.scope == "book" and not again and self:offerBookMap(run.D, report()) then return end
            self:scanDone(report(), again)
        end
    end,
}
