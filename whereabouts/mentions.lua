-- The list of mentions of a place: where in the book each of its names stands,
-- with the page, the chapter and a few words around it. Built from KOReader's
-- own search of the book (findAllText). Pure Lua 5.1.
local M = {}

-- Words of the text on each side of the name.
M.CONTEXT_WORDS = 8

local function trim(s) return (tostring(s or ""):gsub("^%s+", ""):gsub("%s+$", ""):gsub("%s+", " ")) end

-- The names to search for: each written form once, longest first, none under two letters.
function M.names(list)
    local seen, out = {}, {}
    for _, name in ipairs(list) do
        name = trim(name)
        if #name > 1 and not seen[name] then
            seen[name] = true
            out[#out + 1] = name
        end
    end
    table.sort(out, function(a, b)
        if #a ~= #b then return #a > #b end
        return a < b
    end)
    return out
end

-- The quote for a hit: the words before, the name, the words after.
function M.quote(hit)
    local before, after = trim(hit.prev_text), trim(hit.next_text)
    local name = (hit.matched_word_prefix or "") .. (hit.matched_text or "") .. (hit.matched_word_suffix or "")
    return before, trim(name), after
end

-- The rows of the list, in book order. hits: findAllText's results for every
-- name, together. opts: page_of(xp) -> page number, chapter_of(xp) -> its name,
-- last_page: with the spoiler guard on, the last page that may be shown.
-- A hit inside a longer word ("Romania" for "Rome") or found under two names is left out.
function M.rows(hits, opts)
    local seen, rows = {}, {}
    for i, hit in ipairs(hits) do
        local whole = (hit.matched_word_prefix or "") == "" and (hit.matched_word_suffix or "") == ""
        if whole and hit.start and not seen[hit.start] then
            seen[hit.start] = true
            local page = opts.page_of(hit.start)
            if not (opts.last_page and page and page > opts.last_page) then
                local before, name, after = M.quote(hit)
                rows[#rows + 1] = { start = hit.start, stop = hit["end"], page = page, order = i,
                    chapter = opts.chapter_of(hit.start), before = before, name = name, after = after }
            end
        end
    end
    table.sort(rows, function(a, b)
        if a.page ~= b.page then return (a.page or 0) < (b.page or 0) end
        if opts.compare then
            local r = opts.compare(a.start, b.start)
            if r and r ~= 0 then return r == 1 end
        end
        return a.order < b.order
    end)
    return rows
end

return M
