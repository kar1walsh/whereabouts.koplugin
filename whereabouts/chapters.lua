-- Chapter positions for the open book. KOReader-facing: only
-- chapters_from_toc is pure and unit-tested; the rest is checked on a device.
-- SPOILER-CRITICAL: current_pos decides what the spoiler guard lets through.
-- It is the END of the current page, clamped to the end of the current
-- chapter. Extraction saves and restores the reader's position, as in the
-- Chapter Summariser.

local chapters = {}

-- Flattens a TOC (every depth) into {title, xp}, keeping only entries that
-- lie strictly after the previously kept one. compare(a, b) == 1 means b is
-- after a. The first entry is always kept.
function chapters.chapters_from_toc(toc, first_xp, compare)
    local out = {}
    for _, e in ipairs(toc or {}) do
        local xp = e.xpointer
        if type(xp) == "string" and xp ~= "" then
            local prev = out[#out]
            if not prev or compare(prev.xp, xp) == 1 then
                out[#out + 1] = { title = e.title or "", xp = xp }
            end
        end
    end
    if #out == 0 then return { { title = "", xp = first_xp } } end
    return out
end

-- Where page_text extraction starts. Normally the page start; but when the
-- page's chapter began inside the previous page (after that page's start),
-- start at the chapter start so no text is skipped. Returns chapter index and
-- start xp. compare(a, b) == 1 means b is after a.
function chapters.extraction_start(list, page_start, prev_start, compare)
    local idx = 1
    for i, c in ipairs(list) do
        local r = compare(c.xp, page_start)
        if r == 0 or r == 1 then idx = i else break end
    end
    local c = list[idx]
    if prev_start and compare(prev_start, c.xp) == 1 and compare(c.xp, page_start) == 1 then
        return idx, c.xp
    end
    return idx, page_start
end

-- Text before the first entry that is too long for a title page: a badly made
-- table of contents starts late. (Books scanned before this was looked at keep
-- their chapters: none has more than half of it.)
chapters.MAX_FRONT = 8000

local C = {}
C.__index = C

function chapters.new(ui)
    return setmetatable({ ui = ui }, C)
end

function C:doc()
    return self.ui and self.ui.document
end

-- Runs fn and puts the reader back where they were; returns pcall's results.
-- By page or scroll offset, never gotoXPointer: KOReader caches getXPointer
-- until gotoPage or gotoPos, so after gotoXPointer it answers with the place
-- just left, and the next save and restore would move the reader there.
function C:keeping_place(fn, ...)
    local doc = self:doc()
    local scroll = self.ui.view and self.ui.view.view_mode == "scroll"
    local ok_place, place
    if scroll then ok_place, place = pcall(doc.getCurrentPos, doc)
    else ok_place, place = pcall(doc.getCurrentPage, doc) end
    local ok, result = pcall(fn, ...)
    if ok_place and place then
        pcall(scroll and doc.gotoPos or doc.gotoPage, doc, place)
    end
    return ok, result
end

function C:supported()
    local doc = self:doc()
    return doc ~= nil and type(doc.getTextFromXPointers) == "function"
end

-- The true document end, probed as in the Chapter Summariser; restores the
-- reading position afterwards.
function C:doc_end()
    if self._doc_end ~= nil then return self._doc_end or nil end
    local doc = self:doc()
    local ok_count, page_count = pcall(doc.getPageCount, doc)
    if not ok_count or not tonumber(page_count) or page_count < 1 then
        self._doc_end = false
        return nil
    end

    local ok_start, saved_xp = pcall(doc.getXPointer, doc)
    if not ok_start then saved_xp = nil end
    local after_last_page, after_goto
    pcall(function()
        local c = doc:getPageXPointer(page_count + 1)
        if c and c ~= saved_xp then after_last_page = c end
    end)
    self:keeping_place(function()
        doc:gotoPos(2 ^ 30)
        local c = doc:getXPointer()
        if c and c ~= saved_xp then after_goto = c end
    end)

    local function is_valid(c)
        if not c or c == saved_xp then return false end
        local ok, valid = pcall(function()
            return doc:isXPointerInDocument(c)
                and (not saved_xp or doc:compareXPointers(saved_xp, c) == 1)
        end)
        return ok and valid == true
    end

    local result
    if is_valid(after_last_page) then
        result = after_last_page
    elseif is_valid(after_goto) then
        local ok_page, page = pcall(doc.getPageFromXPointer, doc, after_goto)
        if not ok_page or not page or page == page_count then result = after_goto end
    end
    if not result then
        local ok_last, last_xp = pcall(doc.getPageXPointer, doc, page_count)
        if ok_last then result = last_xp end
    end
    result = self:last_word(page_count, result) or result
    self._doc_end = result or false  -- cache failure too: probing moves the reader
    return result
end

-- The probes above may give the top of the last page: the end of its last word,
-- when that is later. nil when it cannot be had.
function C:last_word(page_count, known)
    local doc = self:doc()
    if type(doc.getTextFromPositions) ~= "function" then return nil end
    local ok, found = self:keeping_place(function()
        local Screen = require("device").screen
        doc:gotoPage(page_count)
        return doc:getTextFromPositions({ x = 0, y = 0 }, { x = Screen:getWidth() - 1, y = Screen:getHeight() - 1 }, true)
    end)
    local xp = ok and type(found) == "table" and found.pos1
    if type(xp) == "string" and (not known or self:compare(known, xp) == 1) then return xp end
end

function C:compare(a, b)
    local doc = self:doc()
    local ok, r = pcall(doc.compareXPointers, doc, a, b)
    return ok and r or nil
end

function C:list()
    if self._list then return self._list end
    local doc = self:doc()
    local toc_mod = self.ui.toc
    if toc_mod and toc_mod.fillToc then pcall(toc_mod.fillToc, toc_mod) end
    local entries = {}
    for _, e in ipairs((toc_mod and toc_mod.toc) or {}) do
        local xp = e.xpointer
        if (type(xp) ~= "string" or xp == "") and e.page and doc.getPageXPointer then
            local ok, px = pcall(doc.getPageXPointer, doc, e.page)
            if ok then xp = px end
        end
        entries[#entries + 1] = { title = e.title, xpointer = xp, depth = e.depth }
    end
    local ok_first, first_xp = pcall(doc.getPageXPointer, doc, 1)
    if not ok_first then first_xp = nil end
    self._list = chapters.chapters_from_toc(entries, first_xp, function(a, b)
        return self:compare(a, b)
    end)
    local first = self._list[1].xp
    if first_xp and first ~= first_xp and self:compare(first_xp, first) == 1 then
        local ok, text = self:keeping_place(doc.getTextFromXPointers, doc, first_xp, first, false)
        if ok and type(text) == "string" and #text > chapters.MAX_FRONT then
            table.insert(self._list, 1, { title = "", xp = first_xp })
        end
    end
    return self._list
end

-- Number of chapters (at least 1) and the title of chapter i ("" when it has none).
function C:count()
    return #self:list()
end

function C:title(i)
    local c = self:list()[i]
    return c and c.title or ""
end

function C:chapter_end(i)
    local list = self:list()
    if list[i + 1] then return list[i + 1].xp end
    return self:doc_end()
end

-- Pages in each chapter (a chapter starting mid-page shares that page), for
-- estimates only. No text is extracted.
function C:page_counts()
    local doc, out = self:doc(), {}
    local list = self:list()
    local ok, total = pcall(doc.getPageCount, doc)
    if not ok or not tonumber(total) then return out end
    local function page_of(i)
        if not list[i] then return total + 1 end
        local ok_page, page = pcall(doc.getPageFromXPointer, doc, list[i].xp)
        return ok_page and tonumber(page) or nil
    end
    local from = page_of(1)
    for i = 1, #list do
        local to = page_of(i + 1)
        if from and to then out[i] = math.max(1, to - from) end
        from = to
    end
    return out
end

-- The whole text of chapter i, from its start to chapter_end(i): offsets in
-- it match offset_in. Saves and restores the reading position. nil on
-- failure; "" for a chapter with no text (it does not end after its start).
-- Parent side only: a forked scan child must not call crengine.
function C:chapter_text(i)
    local c = self:list()[i]
    if not c then return nil end
    local end_xp = self:chapter_end(i)
    if not end_xp then return nil end
    local order = self:compare(c.xp, end_xp)
    if order == nil then return nil end
    if order ~= 1 then return "" end
    local doc = self:doc()
    local ok, text = self:keeping_place(doc.getTextFromXPointers, doc, c.xp, end_xp, false)
    if not ok or type(text) ~= "string" then return nil end
    return text
end

-- Byte offset of xp within chapter i (text from chapter start to xp). An xp
-- before the chapter start (text before the first TOC entry) is offset 0.
-- Extraction is slow late in a long chapter, so results are cached per
-- (chapter, xp) for the life of this object, i.e. until the book is closed.
function C:offset_in(i, xp)
    local start = self:list()[i].xp
    if start == xp then return 0 end
    self._offsets = self._offsets or {}
    local key = i .. "\0" .. tostring(xp)
    local cached = self._offsets[key]
    if cached then return cached end
    local off = 0
    if self:compare(start, xp) ~= -1 then
        local doc = self:doc()
        local ok, text = self:keeping_place(doc.getTextFromXPointers, doc, start, xp, false)
        if ok and type(text) == "string" then off = #text end
    end
    self._offsets[key] = off
    return off
end

-- Index of the last chapter that starts at or before xp.
function C:chapter_of(xp)
    local idx = 1
    for i, c in ipairs(self:list()) do
        local r = self:compare(c.xp, xp)
        if r == 0 or r == 1 then idx = i else break end
    end
    return idx
end

function C:position_of(xp)
    local i = self:chapter_of(xp)
    return { ch = i, off = self:offset_in(i, xp) }
end

-- Returns chapter index, page start xp, and the safe end xp of the current
-- page (next page start, clamped to the chapter end).
function C:page_bounds()
    local doc = self:doc()
    local page = doc:getCurrentPage()
    local start_xp = doc:getPageXPointer(page)
    local i = self:chapter_of(start_xp)
    local end_xp
    if page < doc:getPageCount() then
        end_xp = doc:getPageXPointer(page + 1)
    else
        end_xp = self:doc_end()
    end
    local ch_end = self:chapter_end(i)
    if ch_end and end_xp then
        local r = self:compare(ch_end, end_xp)
        -- Clamp to the chapter end when the next page starts at or after it.
        -- Fail closed: if the comparison fails, end at the page start.
        if r == nil then end_xp = start_xp
        elseif r == 0 or r == 1 then end_xp = ch_end end
    end
    return i, start_xp, end_xp, page
end

function C:current_pos()
    local i, _, end_xp = self:page_bounds()
    if not end_xp then return { ch = i, off = 0 } end
    return { ch = i, off = self:offset_in(i, end_xp) }
end

-- The text of the page n pages before this one; nil when there is none.
function C:text_before(n)
    local doc = self:doc()
    local page = doc:getCurrentPage() - n
    if page < 1 then return nil end
    local from, to = doc:getPageXPointer(page), doc:getPageXPointer(page + 1)
    local ok, text = self:keeping_place(doc.getTextFromXPointers, doc, from, to, false)
    return ok and type(text) == "string" and text or nil
end

-- The text of the page and where it starts. text_only: leaves out the position,
-- which is slow to work out late in a long chapter.
function C:page_text(text_only)
    local doc = self:doc()
    local i, start_xp, end_xp, page = self:page_bounds()
    local prev_start
    if page > 1 then
        local ok, px = pcall(doc.getPageXPointer, doc, page - 1)
        if ok then prev_start = px end
    end
    local idx, from_xp = chapters.extraction_start(self:list(), start_xp, prev_start,
        function(a, b) return self:compare(a, b) end)
    i, start_xp = idx, from_xp
    local pos_from = not text_only and { ch = i, off = self:offset_in(i, start_xp) } or nil
    if not end_xp or self:compare(start_xp, end_xp) ~= 1 then return "", pos_from end
    local ok, text = self:keeping_place(doc.getTextFromXPointers, doc, start_xp, end_xp, false)
    if not ok or type(text) ~= "string" then text = "" end
    return text, pos_from
end

return chapters
