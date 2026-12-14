-- Splits chapters into Gemini request chunks, and counts the requests.
-- Short neighbouring chapters share a chunk; a long chapter is split into
-- parts, one request each.
local ai_chunks = {}

ai_chunks.MAX_CHARS = 60000

-- True when chapter ch (len characters) may join a chunk that ends with
-- chapter last and holds size characters. Used for planning, and at send time
-- when each chapter's real length is known only once it has been extracted.
function ai_chunks.joins(last, size, ch, len)
    return last == ch - 1 and size + len <= ai_chunks.MAX_CHARS
end

-- lengths[i]: characters in chapter i (nil when unknown, for books scanned
-- by an older version). chapters: ordered chapter numbers wanted. done[i]:
-- already sent, skipped. Returns { { chapters = { i, ... }, parts = n }, ... }.
-- A chapter with no known length is its own chunk of one part and never joins
-- its neighbours; the real text is split at send time.
function ai_chunks.plan(lengths, chapters, done)
    local max = ai_chunks.MAX_CHARS
    local out, cur, cur_len, last = {}, nil, 0, nil
    for _, i in ipairs(chapters) do
        if not (done and done[i]) then
            local len = lengths and lengths[i]
            if not len or len > max then
                cur = nil
                out[#out + 1] = { chapters = { i }, parts = len and math.ceil(len / max) or 1 }
            elseif cur and ai_chunks.joins(last, cur_len, i, len) then
                cur.chapters[#cur.chapters + 1] = i
                cur_len = cur_len + len
            else
                cur = { chapters = { i }, parts = 1 }
                cur_len = len
                out[#out + 1] = cur
            end
            last = i
        else
            cur = nil
        end
    end
    return out
end

function ai_chunks.requests(plan)
    local n = 0
    for _, c in ipairs(plan) do n = n + c.parts end
    return n
end

-- Characters on a page, when nothing in the book has been measured yet, and
-- the limits for a figure taken from the book (a page may be nearly empty).
local PAGE_CHARS, PAGE_MIN, PAGE_MAX = 1800, 500, 4000
-- A length worked out from pages may be this far out, either way.
local DOUBT = 0.3

-- A rough range for the confirmation screen, without reading the book.
-- args: chapters (wanted, in order), lengths (known, by chapter; may be
-- missing), pages (pages in each chapter, for the others) and page_chars (text on
-- the current page, used only when no chapter has been measured).
-- Returns { low, high (requests), chars, measured (every length is known) }.
function ai_chunks.estimate(args)
    local lengths, pages = args.lengths or {}, args.pages or {}
    local known_chars, known_pages = 0, 0
    for i, len in pairs(lengths) do
        if (pages[i] or 0) > 0 then
            known_chars, known_pages = known_chars + len, known_pages + pages[i]
        end
    end
    local per_page = known_pages > 0 and known_chars / known_pages or args.page_chars or PAGE_CHARS
    per_page = math.max(PAGE_MIN, math.min(PAGE_MAX, per_page))
    local out = { chars = 0, measured = true }
    local small, big = {}, {}
    for _, i in ipairs(args.chapters) do
        local len = lengths[i]
        if len then
            small[i], big[i] = len, len
        else
            out.measured = false
            len = math.floor(math.max(1, pages[i] or 1) * per_page)
            small[i], big[i] = math.floor(len * (1 - DOUBT)), math.ceil(len * (1 + DOUBT))
        end
        out.chars = out.chars + len
    end
    out.low = ai_chunks.requests(ai_chunks.plan(small, args.chapters))
    out.high = 0
    for _, c in ipairs(ai_chunks.plan(big, args.chapters)) do
        -- A long chapter is cut at paragraphs, which can take one part more.
        out.high = out.high + c.parts + (c.parts > 1 and 1 or 0)
    end
    return out
end

-- Splits text into parts of at most max characters, each ending at the last
-- paragraph break ("\n") before the limit, or exactly at the limit when there
-- is none. off is the number of bytes before the part (0 for the first), like
-- base_off in the scan.
function ai_chunks.split(text, max)
    max = max or ai_chunks.MAX_CHARS
    local out, pos, n = {}, 1, #text
    while pos <= n do
        local stop = pos + max - 1
        if stop >= n then
            stop = n
        else
            local cut
            -- A newline at the very first byte would make a one-byte part.
            for k = stop, pos + 1, -1 do
                if text:byte(k) == 10 then cut = k; break end
            end
            if not cut then
                -- Cutting at the limit: never split a UTF-8 character, so
                -- step back off any continuation byte (128 to 191).
                local k = stop
                while k > pos and text:byte(k + 1) >= 128 and text:byte(k + 1) <= 191 do
                    k = k - 1
                end
                cut = k > pos and k or stop
            end
            stop = cut
        end
        out[#out + 1] = { text = text:sub(pos, stop), off = pos - 1 }
        pos = stop + 1
    end
    return out
end

return ai_chunks
