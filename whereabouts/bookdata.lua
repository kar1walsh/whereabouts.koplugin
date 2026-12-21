-- Per-book data (places, mentions, user edits) and the spoiler filter.
-- Pure Lua 5.1.
local bookdata = {}

-- Times a name must speak or act to be a character of the book. The counts are
-- in D.ai.characters, by norm.
bookdata.MIN_SIGNS = 2

local VERSION = 2

-- Two mentions of the same name for the same place within this many bytes of
-- each other in one chapter are the same occurrence (re-scans, overlapping
-- extractions).
bookdata.DUP_WINDOW = 64
bookdata.VERSION = VERSION

function bookdata.new()
    return {
        version = VERSION,
        pack_version = nil,
        places = {},
        mentions = {},
        auto_resolved = {},
        -- chosen: the names in resolved that the reader tied to a place.
        -- The rest of resolved are automatic picks (see mark_hand_made).
        edits = { resolved = {}, removed = {}, chosen = {} },
        scan = { done = {}, chapters = nil },
        next_custom = 1,
    }
end

-- Each mention belongs to one layer: what Gemini confirmed, what the offline
-- scan guessed, or what the reader did. Layers never merge.
local LAYERS = { ai = "ai", lookup = "reader", manual = "reader" }
function bookdata.layer(m)
    return LAYERS[m.source] or "offline"
end

-- Saved data this code can work with. newer: written by a later version,
-- where a missing part means it was moved, not that the book is empty.
local function well_formed(t, newer)
    local function tables(parent, names, required)
        for _, name in ipairs(names) do
            local v = parent[name]
            if not (type(v) == "table" or (v == nil and not required)) then return false end
        end
        return true
    end
    if not tables(t, { "places", "mentions", "edits" }, newer) then return false end
    if not tables(t, { "auto_resolved", "scan", "ai" }) then return false end
    if t.next_custom ~= nil and type(t.next_custom) ~= "number" then return false end
    if not tables(t.edits or {}, { "resolved", "removed" }, newer) then return false end
    if not tables(t.edits or {}, { "chosen", "split", "hidden", "symbols" }) then return false end
    for _, to in pairs((t.edits or {}).split or {}) do
        if type(to) ~= "table" then return false end
    end
    if not tables(t.scan or {}, { "done", "lengths", "people", "region" }) then return false end
    if not tables(t.ai or {}, { "done", "redo", "partial", "unresolved", "context", "lengths", "not_places" }) then return false end
    for key, p in pairs(t.places or {}) do
        -- A place of a fictional world has no position until it is found on the book's map.
        local placed = type(p) == "table" and (type(p.lat) == "number" and type(p.lon) == "number"
            or p.invented == true and p.lat == nil and p.lon == nil)
        if type(key) ~= "string" or not placed then return false end
    end
    local n = 0
    for _, m in pairs(t.mentions or {}) do
        n = n + 1
        if type(m) ~= "table" or type(m.key) ~= "string" or type(m.ch) ~= "number"
            or type(m.off) ~= "number" then return false end
    end
    return n == #(t.mentions or {})
end

-- Books from before edits.chosen: marks the names the data proves the reader
-- tied to a place by hand, which are the custom places (added on the map or
-- marked fictional) and Add a place. An earlier Show on Map stored its own
-- picks and the reader's alike, so those stay unmarked: unverified.
local function mark_hand_made(D)
    local chosen = {}
    for norm, key in pairs(D.edits.resolved) do
        if D.places[key] and D.places[key].custom then chosen[norm] = true end
    end
    for _, m in ipairs(D.mentions) do
        if m.source == "manual" and m.norm and D.edits.resolved[m.norm] == m.key then
            chosen[m.norm] = true
        end
    end
    D.edits.chosen = chosen
end

-- The book data in t (nil: a book never saved). Returns a second value,
-- "unexpected", with an empty book when t is not data this code understands:
-- the caller must then not save over it. A later version's data keeps its
-- version number and the fields not known here.
function bookdata.migrate(t)
    if t == nil then return bookdata.new() end
    if type(t) ~= "table" or type(t.version) ~= "number" or t.version < 1
        or not well_formed(t, t.version > VERSION) then
        return bookdata.new(), "unexpected"
    end
    t.version = math.max(t.version, VERSION)
    t.scan = t.scan or {}
    t.scan.done = t.scan.done or {}
    t.next_custom = t.next_custom or 1
    t.places = t.places or {}
    t.mentions = t.mentions or {}
    t.auto_resolved = t.auto_resolved or {}
    t.edits = t.edits or {}
    t.edits.resolved = t.edits.resolved or {}
    t.edits.removed = t.edits.removed or {}
    if not t.edits.chosen then mark_hand_made(t) end
    bookdata.tidy_maps(t)
    return t
end

function bookdata.add_place(D, row)
    local key = "g" .. row.id
    if not D.places[key] then
        D.places[key] = {
            key = key, id = row.id, name = row.name, lat = row.lat, lon = row.lon,
            country = row.country, country_name = row.country_name,
            admin1 = row.admin1, kind = row.kind, fictional = false,
        }
    end
    return key
end

-- "the hague" and "hague" are one name: Gemini's results leave the article
-- out, while what the reader selected or typed may have it.
local function other_form(norm)
    return norm:match("^the (.+)$") or "the " .. norm
end

local function same_name(a, b)
    return a == b or (a ~= nil and b ~= nil and other_form(a) == b) or false
end
bookdata.same_name = same_name

-- True when the reader removed this name from the book.
function bookdata.is_removed(D, norm)
    return (D.edits.removed[norm] or D.edits.removed[other_form(norm)]) and true or false
end

-- True when position a is strictly before position b.
function bookdata.before(a, b)
    if a.ch ~= b.ch then return a.ch < b.ch end
    return a.off < b.off
end

local function same_occurrence(a, b)
    return bookdata.layer(a) == bookdata.layer(b) and a.key == b.key and a.norm == b.norm and a.ch == b.ch
        and math.abs(a.off - b.off) <= bookdata.DUP_WINDOW
end

-- What mention to lacks of another copy of it. quote_off: where the passage ends,
-- when that is further on than the mention.
local function take_quote(to, from)
    if not to.quote and from.quote then
        to.quote = from.quote
        local ends = from.quote_off or from.off
        to.quote_off = ends > to.off and ends or nil
    end
    to.times = to.times or from.times
end

function bookdata.add_mention(D, m)
    if m.norm and bookdata.is_removed(D, m.norm) then return end
    local list = D.mentions
    -- i = index of the last mention that is not after m.
    local i = #list
    while i >= 1 and bookdata.before(m, list[i]) do i = i - 1 end
    -- Same occurrence already stored? Keep the later offset (fails closed
    -- for the spoiler guard).
    local j = i
    while j >= 1 and list[j].ch == m.ch and m.off - list[j].off <= bookdata.DUP_WINDOW do
        if same_occurrence(list[j], m) then
            if list[j].off == m.off then
                take_quote(list[j], m)
                return
            end
            take_quote(m, list[j])
            -- Stored one is earlier: replace it, but keep a page source (a
            -- rescan must not turn it into "scan", which clear_scanned drops).
            if list[j].source and list[j].source ~= "scan" then m.source = list[j].source end
            table.remove(list, j)
            i = i - 1
            break
        end
        j = j - 1
    end
    j = i + 1
    while j <= #list and list[j].ch == m.ch and list[j].off - m.off <= bookdata.DUP_WINDOW do
        if same_occurrence(list[j], m) then -- stored one is later
            take_quote(list[j], m)
            return
        end
        j = j + 1
    end
    table.insert(list, i + 1, m)
end

-- Ties a name to a place. Not the reader's own choice: see choose.
function bookdata.resolve(D, norm, key)
    if D.edits.resolved[norm] ~= key then D.edits.chosen[norm] = nil end
    D.edits.resolved[norm] = key
end

-- The reader tied this name to a place: it wins over every automatic result.
function bookdata.choose(D, norm, key)
    D.edits.resolved[norm] = key
    D.edits.chosen[norm] = true
end

-- The place the reader chose for a name, or nil.
function bookdata.choice(D, norm)
    for _, n in ipairs({ norm, other_form(norm) }) do
        local key = D.edits.chosen[n] and D.edits.resolved[n]
        if key and D.places[key] then return key end
    end
    return nil
end

function bookdata.resolved(D, norm)
    return D.edits.resolved[norm]
end

-- Distinct norms of the mentions of `key`, in first-mention order.
function bookdata.norms_of(D, key)
    local seen, out = {}, {}
    for _, m in ipairs(D.mentions) do
        if m.key == key and m.norm and not seen[m.norm] then
            seen[m.norm] = true
            out[#out + 1] = m.norm
        end
    end
    return out
end

-- A position for a fictional place at anchor (a row): a little further east for
-- each one already there, so their pins do not cover each other.
local FICTIONAL_STEP = 0.03 -- degrees of longitude
function bookdata.beside(D, anchor)
    local n = 0
    for _, p in pairs(D.places) do
        if p.fictional and p.anchor == anchor.name and p.lat == anchor.lat then n = n + 1 end
    end
    return anchor.lat, anchor.lon + FICTIONAL_STEP * n
end

-- fields = {name, lat, lon, fictional, anchor, country, country_name, admin1, kind}
function bookdata.add_custom_place(D, fields)
    local key = "u" .. D.next_custom
    D.next_custom = D.next_custom + 1
    D.places[key] = {
        key = key, name = fields.name, lat = fields.lat, lon = fields.lon,
        country = fields.country, country_name = fields.country_name,
        admin1 = fields.admin1, kind = fields.kind,
        fictional = fields.fictional and true or false,
        anchor = fields.anchor, custom = true,
    }
    return key
end

-- Places the reader keeps off the map (Hide from Map). They stay in the book and
-- in its list, and a new scan leaves them hidden.
function bookdata.is_hidden(D, key)
    return D.edits.hidden ~= nil and D.edits.hidden[key] == true
end

function bookdata.set_hidden(D, key, hidden)
    D.edits.hidden = D.edits.hidden or {}
    D.edits.hidden[key] = hidden and true or nil
end

-- The place is removed, or its names go to another: what was set on it goes too.
function bookdata.clear_marks(D, key)
    if D.edits.hidden then D.edits.hidden[key] = nil end
    if D.edits.symbols then D.edits.symbols[key] = nil end
end

-- Whether the reader has set something on the place itself. It is then kept while
-- a new scan has yet to find it again.
function bookdata.is_marked(D, key)
    return bookdata.is_hidden(D, key) or (D.edits.symbols or {})[key] ~= nil
end

local function referenced(D, key)
    for _, m in ipairs(D.mentions) do
        if m.key == key then return true end
    end
    return false
end

-- Drops the places among keys that no mention, name or edit refers to any more.
local function prune(D, keys)
    for key in pairs(keys) do
        local used = referenced(D, key) or bookdata.is_marked(D, key)
        for _, k in pairs(D.edits.resolved) do used = used or k == key end
        for _, k in pairs(D.auto_resolved) do used = used or k == key end
        for _, to in pairs(D.edits.split or {}) do
            for from, k in pairs(to) do used = used or from == key or k == key end
        end
        if not used then D.places[key] = nil end
    end
end

-- The reader moves the mentions of old_key under the given norms to new_key. Returns the
-- number moved. old_key's place is dropped once nothing references it.
function bookdata.repoint(D, old_key, new_key, norms)
    local want = {}
    for _, n in ipairs(norms) do
        want[n] = true
        bookdata.choose(D, n, new_key)
        if D.auto_resolved[n] then D.auto_resolved[n] = new_key end
    end
    local moved, keep = {}, {}
    for _, m in ipairs(D.mentions) do
        if m.key == old_key and want[m.norm] then moved[#moved + 1] = m else keep[#keep + 1] = m end
    end
    D.mentions = keep
    for _, m in ipairs(moved) do
        m.key = new_key
        bookdata.add_mention(D, m)
    end
    if old_key ~= new_key then prune(D, { [old_key] = true }) end
    return #moved
end

-- Delete a place and its mentions; its names stay removed in this book.
function bookdata.remove_place(D, key)
    local norms = bookdata.norms_of(D, key)
    local keep = {}
    for _, m in ipairs(D.mentions) do
        if m.key ~= key then keep[#keep + 1] = m end
    end
    D.mentions = keep
    for _, n in ipairs(norms) do
        D.edits.removed[n] = true
        D.edits.resolved[n] = nil
        D.edits.chosen[n] = nil
        D.auto_resolved[n] = nil
    end
    for n, k in pairs(D.auto_resolved) do
        if k == key then D.auto_resolved[n] = nil end
    end
    for n, k in pairs(D.edits.resolved) do
        if k == key then D.edits.resolved[n], D.edits.chosen[n] = nil, nil end
    end
    D.places[key] = nil
    return norms
end

-- Takes out the mentions of norm that drop(m) picks. Returns them.
local function take_mentions(D, norm, drop)
    local taken, keep, keys = {}, {}, {}
    for _, m in ipairs(D.mentions) do
        if same_name(m.norm, norm) and drop(m) then
            taken[#taken + 1] = m
            keys[m.key] = true
        else
            keep[#keep + 1] = m
        end
    end
    D.mentions = keep
    return taken, keys
end

-- The names Gemini left unresolved: takes out those called norm.
local function take_unresolved(D, norm)
    local taken = {}
    for ch, list in pairs(D.ai and D.ai.unresolved or {}) do
        local keep = {}
        for _, u in ipairs(list) do
            if same_name(u.norm, norm) then
                taken[#taken + 1] = { ch = ch, off = u.off, name = u.name, quote = u.quote, quote_off = u.quote_off }
            else
                keep[#keep + 1] = u
            end
        end
        D.ai.unresolved[ch] = keep[1] and keep or nil
    end
    return taken
end

-- Two places in the book have this name, and the reader has not said it is
-- always one of them: Gemini confirmed it at key and somewhere else too.
function bookdata.is_shared(D, norm, key)
    if bookdata.choice(D, norm) then return false end
    for _, m in ipairs(D.mentions) do
        if m.key ~= key and bookdata.layer(m) == "ai" and same_name(m.norm, norm) then return true end
    end
    return false
end

-- The reader corrects one place of a shared name, and not its namesake:
-- what Gemini puts at old_key is at new_key (nil: is no place), now and
-- after later scans. D.edits.split[norm][old_key] = new_key or false.
function bookdata.redirect(D, norm, old_key, new_key)
    D.edits.split = D.edits.split or {}
    local to = D.edits.split[norm] or {}
    D.edits.split[norm] = to
    for from, k in pairs(to) do
        if k == old_key then to[from] = new_key or false end
    end
    to[old_key] = new_key or false
    if new_key == old_key then return end
    local moved = take_mentions(D, norm, function(m) return m.key == old_key and bookdata.layer(m) == "ai" end)
    for _, m in ipairs(new_key and moved or {}) do
        m.key = new_key
        bookdata.add_mention(D, m)
    end
    prune(D, { [old_key] = true })
end

-- Where the reader's corrections put a place Gemini found under a shared
-- name: its key, or false when it was removed.
function bookdata.redirected(D, norm, key)
    local to = (D.edits.split or {})[norm]
    local k = to and to[key]
    if k == nil or (k and not D.places[k]) then return key end
    return k
end

-- The name as a whole is settled: single corrections of it are over, and so
-- is what was saved for its other form ("the hague" for "hague").
local function settle_name(D, norm, keys)
    local other = other_form(norm)
    for _, map in ipairs({ D.edits.resolved, D.auto_resolved }) do
        if map[other] then keys[map[other]] = true end
        map[other] = nil
    end
    D.edits.chosen[other], D.edits.removed[other] = nil, nil
    for _, n in ipairs({ norm, other }) do
        for from, k in pairs((D.edits.split or {})[n] or {}) do
            keys[from] = true
            if k then keys[k] = true end
        end
        if D.edits.split then D.edits.split[n] = nil end
    end
end

-- The reader says which place a name is: every mention of it, from any
-- layer, moves there, and so do the passages Gemini left unresolved.
function bookdata.confirm_name(D, norm, key)
    bookdata.unremove(D, norm)
    local old = D.edits.resolved[norm]
    bookdata.choose(D, norm, key)
    if D.auto_resolved[norm] then D.auto_resolved[norm] = key end
    local moved, keys = take_mentions(D, norm, function(m) return m.key ~= key end)
    for _, m in ipairs(moved) do
        m.key = key
        bookdata.add_mention(D, m)
    end
    for _, u in ipairs(take_unresolved(D, norm)) do
        bookdata.add_mention(D, { key = key, text = u.name, norm = norm, ch = u.ch, off = u.off,
            source = "manual", quote = u.quote, quote_off = u.quote_off })
    end
    if old and old ~= key then keys[old] = true end
    settle_name(D, norm, keys)
    prune(D, keys)
end

-- The reader says a name is not a place: it goes from every layer and no
-- later scan brings it back.
function bookdata.remove_name(D, norm)
    local _, keys = take_mentions(D, norm, function() return true end)
    for _, map in ipairs({ D.edits.resolved, D.auto_resolved }) do
        if map[norm] then keys[map[norm]] = true end
        map[norm] = nil
    end
    D.edits.chosen[norm] = nil
    D.edits.removed[norm] = true
    take_unresolved(D, norm)
    settle_name(D, norm, keys)
    prune(D, keys)
end

-- Drops only what one group of Needs review ("guesses", "unresolved" or
-- "lookups") holds for a name, leaving Gemini's confirmed results for it.
function bookdata.dismiss(D, norm, group)
    if group == "unresolved" then
        take_unresolved(D, norm)
        return
    end
    local layer = group == "guesses" and "offline" or "reader"
    local _, keys = take_mentions(D, norm, function(m) return m.norm == norm and bookdata.layer(m) == layer end)
    local map = group == "guesses" and D.auto_resolved or D.edits.resolved
    if map[norm] then keys[map[norm]] = true end
    map[norm] = nil
    prune(D, keys)
end

-- True when Gemini confirmed this name somewhere in the book.
function bookdata.ai_has(D, norm)
    for _, m in ipairs(D.mentions) do
        if same_name(m.norm, norm) and bookdata.layer(m) == "ai" then return true end
    end
    return false
end

-- True when a layer's results ("offline" or "ai") were made for another
-- chapter list, so their chapter numbers cannot be trusted.
function bookdata.list_changed(D, layer, n_chapters)
    local from = layer == "ai" and (D.ai or {}) or (layer == "offline" and D.scan or {})
    return from.chapters ~= nil and n_chapters ~= nil and from.chapters ~= n_chapters
end

-- Chapters whose AI results are finished and not waiting to be redone.
function bookdata.ai_done(D, n_chapters)
    local A, n = D.ai or {}, 0
    if bookdata.list_changed(D, "ai", n_chapters) then return 0 end
    for ch in pairs(A.done or {}) do
        if not (A.redo or {})[ch] then n = n + 1 end
    end
    return n
end

-- True when there is any work of an AI scan to lose, finished or not.
function bookdata.ai_any(D)
    local A = D.ai or {}
    for _, name in ipairs({ "done", "partial", "unresolved" }) do
        if next(A[name] or {}) ~= nil then return true end
    end
    for _, m in ipairs(D.mentions) do
        if bookdata.layer(m) == "ai" then return true end
    end
    return false
end

-- Drops every AI result (the reader agreed to start afresh). Choices stay.
function bookdata.reset_ai(D)
    local keep, keys = {}, {}
    for _, m in ipairs(D.mentions) do
        if bookdata.layer(m) == "ai" then keys[m.key] = true else keep[#keep + 1] = m end
    end
    D.mentions, D.ai = keep, nil
    prune(D, keys)
end

function bookdata.unremove(D, norm)
    D.edits.removed[norm], D.edits.removed[other_form(norm)] = nil, nil
end

local function drop_scan_mentions(D)
    local keep = {}
    for _, m in ipairs(D.mentions) do
        if m.source ~= "scan" then keep[#keep + 1] = m end
    end
    D.mentions = keep
end

-- Drop scan results (not page, lookup or manual mentions), progress, what
-- the scan learned (people, the book's countries) and the automatic picks,
-- so a new scan decides afresh. Hand edits and the chapter lengths stay.
function bookdata.clear_scanned(D)
    local keys = {}
    for _, m in ipairs(D.mentions) do if m.source == "scan" then keys[m.key] = true end end
    drop_scan_mentions(D)
    D.scan = { done = {}, chapters = nil, lengths = D.scan.lengths }
    D.auto_resolved = {}
    prune(D, keys)
end

-- The same for one chapter, before it is scanned offline again.
function bookdata.clear_scanned_chapter(D, ch)
    local keep, keys = {}, {}
    for _, m in ipairs(D.mentions) do
        if m.source == "scan" and m.ch == ch then keys[m.key] = true else keep[#keep + 1] = m end
    end
    D.mentions = keep
    D.scan.done[ch] = nil
    prune(D, keys)
end

-- Starts the scan record for a book of n_chapters. Results from a different
-- chapter list carry chapter numbers that no longer fit (duplicates, and a
-- spoiler guard that lets later mentions through). They are set aside in
-- D.scans_aside, not dropped, and come back if the old list does. True when
-- the stored data changed (the caller saves).
local function reset_scan(D, n_chapters)
    local stale = D.scan.chapters ~= nil
    local aside = D.scans_aside or {}
    local back
    for i = #aside, 1, -1 do
        if aside[i].scan.chapters == n_chapters then back = table.remove(aside, i) end
    end
    if stale then
        local old = { scan = D.scan, mentions = {} }
        for _, m in ipairs(D.mentions) do
            if m.source == "scan" then old.mentions[#old.mentions + 1] = m end
        end
        drop_scan_mentions(D)
        aside[#aside + 1] = old
    end
    D.scan = back and back.scan or { done = {}, chapters = n_chapters }
    for _, m in ipairs(back and back.mentions or {}) do bookdata.add_mention(D, m) end
    D.scans_aside = aside[1] and aside or nil
    return stale or back ~= nil
end

-- Callers check scan_status first, so a changed chapter list is dealt with
-- before results for the new list are applied. The length (characters in the
-- chapter) is optional; D.scan.lengths is made on first use, so books saved
-- by older versions still work.
function bookdata.mark_scanned(D, ch, n_chapters, length)
    if D.scan.chapters ~= n_chapters then reset_scan(D, n_chapters) end
    D.scan.done[ch] = true
    if length then
        D.scan.lengths = D.scan.lengths or {}
        D.scan.lengths[ch] = length
    end
end

-- Returns chapters done, total, and whether a changed chapter list just
-- restarted progress and set the old scan results aside (the book needs saving).
function bookdata.scan_status(D, n_chapters)
    local reset = false
    if D.scan.chapters ~= nil and D.scan.chapters ~= n_chapters then
        reset = reset_scan(D, n_chapters)
    end
    local n = 0
    for _ in pairs(D.scan.done) do n = n + 1 end
    return n, n_chapters, reset
end

function bookdata.visible(D, pos, guard_on)
    if guard_on == false then
        local all = {}
        for i, m in ipairs(D.mentions) do all[i] = m end
        return all
    end
    local out = {}
    for _, m in ipairs(D.mentions) do
        if not bookdata.before(pos, m) then out[#out + 1] = m end
    end
    return out
end

function bookdata.places_of(D, mentions)
    local seen, out = {}, {}
    for _, m in ipairs(mentions) do
        if not seen[m.key] and D.places[m.key] then
            seen[m.key] = true
            out[#out + 1] = D.places[m.key]
        end
    end
    return out
end

-- Kind of book --------------------------------------------------------------------

-- real: set in the real world; real_invented: the real world with fictional places;
-- invented: a fictional world. Books saved before this was known count as real.
bookdata.KINDS = { real = true, real_invented = true, invented = true }

function bookdata.kind(D)
    return bookdata.KINDS[D.kind] and D.kind or "real"
end

-- source: "ai" (from a scan) or "reader". Never replaces the reader's own choice
-- with the AI's. True when the kind was set.
function bookdata.set_kind(D, kind, source)
    if not bookdata.KINDS[kind] or (source ~= "ai" and source ~= "reader") then return false end
    if source == "ai" and D.kind_source == "reader" then return false end
    D.kind, D.kind_source = kind, source
    return true
end

-- The kind with most votes after one more for kind (ties keep the current one);
-- the reader's own choice always stays. Saves nothing.
function bookdata.kind_after_vote(D, kind)
    if D.kind_source == "reader" then return bookdata.kind(D) end
    local votes = {}
    if type(D.kind_votes) == "table" then
        for k, n in pairs(D.kind_votes) do votes[k] = n end
    elseif D.kind_source == "ai" then
        votes[bookdata.kind(D)] = 1 -- saved before votes were kept
    end
    if bookdata.KINDS[kind] then votes[kind] = (votes[kind] or 0) + 1 end
    local best = D.kind_source and bookdata.kind(D) or nil
    for k, n in pairs(votes) do
        if bookdata.KINDS[k] and (not best or n > (votes[best] or 0)) then best = k end
    end
    return best or "real"
end

-- Each scan reply says what kind of world the book is set in: a later majority
-- corrects the first answer.
function bookdata.vote_kind(D, kind)
    if not bookdata.KINDS[kind] then return end
    local after = bookdata.kind_after_vote(D, kind)
    if type(D.kind_votes) ~= "table" then
        D.kind_votes = D.kind_source == "ai" and { [bookdata.kind(D)] = 1 } or {}
    end
    D.kind_votes[kind] = (D.kind_votes[kind] or 0) + 1
    if D.kind_source ~= "reader" then bookdata.set_kind(D, after, "ai") end
end

-- "history" (what really happened: biographies and travel too), "fiction", or nil: not
-- known. The spoiler guard follows it (Whereabouts:guardOn).
bookdata.GENRES = { history = true, fiction = true }

function bookdata.genre(D)
    return bookdata.GENRES[D.genre] and D.genre or nil
end

-- The reader's own choice: scans leave it alone from then on.
function bookdata.set_genre(D, genre)
    if bookdata.GENRES[genre] then D.genre, D.genre_source = genre, "reader" end
end

-- Each scan reply gives its view: most of them decide, and a tie changes nothing.
function bookdata.vote_genre(D, genre)
    if not bookdata.GENRES[genre] or D.genre_source == "reader" then return end
    local votes = type(D.genre_votes) == "table" and D.genre_votes or {}
    votes[genre] = (tonumber(votes[genre]) or 0) + 1
    D.genre_votes = votes
    local now = bookdata.genre(D)
    if not now or votes[genre] > (tonumber(votes[now]) or 0) then D.genre, D.genre_source = genre, "ai" end
end

-- The book's own maps ---------------------------------------------------------------

-- A book has the world map and up to MAX_MAPS of its own pictures. Each place
-- keeps where it is on each of them: spots[id] = { u, v, how = "drawn" | "near" }.
bookdata.MAX_MAPS = 6

-- Books saved with one map (D.book_map, p.u / p.v / p.on_map) move into map m1.
local function migrate_maps(D)
    local old = D.book_map
    D.book_map = nil
    if type(old) ~= "table" or type(old.path) ~= "string" then
        for _, p in pairs(D.places or {}) do p.u, p.v, p.on_map = nil, nil, nil end
        return
    end
    local read = false
    for _, p in pairs(D.places or {}) do
        if p.on_map ~= nil then read = true end
        if p.u and p.v and (p.on_map == true or p.on_map == "near") then
            bookdata.set_spot(p, "m1", p.u, p.v, p.on_map == true and "drawn" or "near")
        end
        p.u, p.v, p.on_map = nil, nil, nil
    end
    D.maps = { { id = "m1", path = old.path, w = old.w, h = old.h, read = read } }
    D.next_map = 2
end

-- { { id, path, w, h, title, read } ... }, in the order they were chosen.
function bookdata.maps(D)
    if D.book_map ~= nil then migrate_maps(D) end
    if type(D.maps) ~= "table" then D.maps = {} end
    return D.maps
end

function bookdata.map(D, id)
    for _, m in ipairs(bookdata.maps(D)) do if m.id == id then return m end end
    return nil
end

-- pic: { path, w, h, title }. The new map's id, or nil when the book has
-- MAX_MAPS already or the picture is one of them.
function bookdata.add_map(D, pic)
    local maps = bookdata.maps(D)
    if #maps >= bookdata.MAX_MAPS then return nil end
    for _, m in ipairs(maps) do if m.path == pic.path then return nil end end
    local n = math.max(D.next_map or 1, #maps + 1)
    local id = "m" .. n
    D.next_map = n + 1
    maps[#maps + 1] = { id = id, path = pic.path, w = pic.w, h = pic.h,
        title = pic.title ~= "" and pic.title or nil, read = false }
    return id
end

function bookdata.remove_map(D, id)
    local maps = bookdata.maps(D)
    for i = #maps, 1, -1 do if maps[i].id == id then table.remove(maps, i) end end
    bookdata.clear_spots(D, id)
end

local HOW = { drawn = true, near = true }

local function good_spot(s)
    return type(s) == "table" and type(s.u) == "number" and type(s.v) == "number"
        and s.u == s.u and s.v == s.v and HOW[s.how] and true or false
end

function bookdata.spot(D, place, id)
    if D.book_map ~= nil then migrate_maps(D) end
    local s = type(place.spots) == "table" and place.spots[id]
    return good_spot(s) and s or nil
end

-- Leaves out, on loading, any map or spot that is damaged: a map without its
-- picture's path or size, a second map with the same id or picture, a spot
-- without a position. The rest of the book is kept as it is.
function bookdata.tidy_maps(D)
    local kept, ids, paths = {}, {}, {}
    for _, m in ipairs(bookdata.maps(D)) do
        if type(m) == "table" and type(m.id) == "string" and type(m.path) == "string"
            and type(m.w) == "number" and type(m.h) == "number" and m.w > 0 and m.h > 0
            and not ids[m.id] and not paths[m.path] then
            ids[m.id], paths[m.path] = true, true
            kept[#kept + 1] = m
        end
    end
    D.maps = kept
    for _, p in pairs(D.places or {}) do
        if type(p) == "table" then
            if type(p.spots) == "table" then
                for id, s in pairs(p.spots) do
                    if not good_spot(s) then p.spots[id] = nil end
                end
            end
            if type(p.spots) ~= "table" or next(p.spots) == nil then p.spots = nil end
        end
    end
end

function bookdata.set_spot(place, id, u, v, how)
    place.spots = type(place.spots) == "table" and place.spots or {}
    place.spots[id] = { u = u, v = v, how = how }
end

function bookdata.clear_spots(D, id)
    for _, p in pairs(D.places or {}) do
        if type(p.spots) == "table" then
            p.spots[id] = nil
            if next(p.spots) == nil then p.spots = nil end
        end
    end
end

return bookdata
