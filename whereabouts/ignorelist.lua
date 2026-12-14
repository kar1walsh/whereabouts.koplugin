-- The ignore list: built-in common words and given names, plus the user's
-- additions and un-ignores. Every word is already folded; no folding here.
-- Pure Lua 5.1.
local ignorelist = {}

local function index_of(list, word)
    for i, w in ipairs(list) do
        if w == word then return i end
    end
    return nil
end

-- -> { ignore = set, given = set, entries = { {word=, kind="word"|"name"|"added"} } }
-- Entries are sorted by word and leave out unignored words.
function ignorelist.build(default_words, default_names, added, unignored)
    local off = {}
    for _, w in ipairs(unignored or {}) do off[w] = true end
    local L = { ignore = {}, given = {}, entries = {} }
    local kinds = {}
    local function put(word, kind, set)
        if off[word] then return end
        set[word] = true
        if not kinds[word] then kinds[word] = kind end
    end
    for _, w in ipairs(default_words or {}) do put(w, "word", L.ignore) end
    for _, w in ipairs(default_names or {}) do put(w, "name", L.given) end
    for _, w in ipairs(added or {}) do put(w, "added", L.ignore) end
    for word, kind in pairs(kinds) do
        L.entries[#L.entries + 1] = { word = word, kind = kind }
    end
    table.sort(L.entries, function(a, b) return a.word < b.word end)
    return L
end

-- state = { added = array, unignored = array, defaults = set }.
-- Put a word back on the list. Returns true when something changed.
function ignorelist.add(state, norm)
    local i = index_of(state.unignored, norm)
    if i then
        table.remove(state.unignored, i)
        return true
    end
    if state.defaults[norm] or index_of(state.added, norm) then return false end
    state.added[#state.added + 1] = norm
    return true
end

-- Take a word off the list. Returns true when something changed.
function ignorelist.remove(state, norm)
    local i = index_of(state.added, norm)
    if i then
        table.remove(state.added, i)
        return true
    end
    if state.defaults[norm] and not index_of(state.unignored, norm) then
        state.unignored[#state.unignored + 1] = norm
        return true
    end
    return false
end

return ignorelist
