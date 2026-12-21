-- The order and the pages of the list of places. Pure Lua 5.1.
local listing = {}

-- The groups of the list by kind, in order, and the sorts (symbols.lua) in each.
listing.GROUPS = {
    { id = "towns", "capital", "city", "town" },
    { id = "areas", "country", "region" },
    { id = "nature", "river", "water", "nature" },
    { id = "others", "historic", "other" },
}
local GROUP_OF = {}
for i, group in ipairs(listing.GROUPS) do
    for _, sort in ipairs(group) do GROUP_OF[sort] = i end
end

-- pins: with symbol and count. fold(text): for the alphabet, accents aside.
-- Returns { { pin }, ... } from A to Z, or by kind, each group headed by a
-- { group = id } and the most mentioned first.
-- by_kind: true groups by kind, most mentioned first; "story" keeps the order
-- the places come up in the book; otherwise A–Z.
function listing.rows(pins, fold, by_kind)
    if by_kind == "story" then
        local list = {}
        for i, pin in ipairs(pins) do list[i] = { pin = pin, n = i, first = pin.first or { ch = math.huge, off = 0 } } end
        table.sort(list, function(a, b)
            if a.first.ch ~= b.first.ch then return a.first.ch < b.first.ch end
            if a.first.off ~= b.first.off then return a.first.off < b.first.off end
            return a.n < b.n
        end)
        local out = {}
        for i, e in ipairs(list) do out[i] = { pin = e.pin } end
        return out
    end
    local list = {}
    for i, pin in ipairs(pins) do
        local name = fold(pin.label or pin.place.name or "")
        list[i] = { pin = pin, name = name:gsub("^the (.)", "%1"), n = i }
    end
    table.sort(list, function(a, b)
        if by_kind and (a.pin.count or 0) ~= (b.pin.count or 0) then return (a.pin.count or 0) > (b.pin.count or 0) end
        if a.name ~= b.name then return a.name < b.name end
        return a.n < b.n
    end)
    local out = {}
    if not by_kind then
        for i, e in ipairs(list) do out[i] = { pin = e.pin } end
        return out
    end
    for i, group in ipairs(listing.GROUPS) do
        local headed = false
        for _, e in ipairs(list) do
            if (GROUP_OF[e.pin.symbol] or #listing.GROUPS) == i then
                if not headed then out[#out + 1], headed = { group = group.id }, true end
                out[#out + 1] = { pin = e.pin }
            end
        end
    end
    return out
end

-- My Atlas: countries, capitals, cities and towns apart. A capital is with the cities (or
-- the towns, by its size: pin.size) too.
listing.KINDS = { "country", "capital", "city", "town" }

-- As rows, for the atlas. only: one of KINDS, or nil for all. Also returns how many places.
function listing.atlas(pins, fold, by_kind, only)
    local function of(kind)
        local out = {}
        for _, pin in ipairs(pins) do
            if pin.symbol == kind or pin.symbol == "capital" and (pin.size or "city") == kind then out[#out + 1] = pin end
        end
        return out
    end
    local shown = only and of(only) or pins
    if not by_kind then return listing.rows(shown, fold), #shown end
    local out = {}
    for _, kind in ipairs(only and { only } or listing.KINDS) do
        for i, row in ipairs(listing.rows(of(kind), fold, true)) do
            out[#out + 1] = i == 1 and { group = kind } or row
        end
    end
    return out, #shown
end

-- Cuts rows into pages of height. A heading never ends a page, and a group that
-- goes on over the page has its heading there again.
function listing.pages(rows, height, row_h, head_h)
    local pages, page, used, group = {}, {}, 0, nil
    local function turn()
        pages[#pages + 1], page, used = page, {}, 0
    end
    for _, row in ipairs(rows) do
        if row.group then
            group = row
            if page[1] and used + head_h + row_h > height then turn() end
            page[#page + 1], used = row, used + head_h
        else
            if page[1] and used + row_h > height then
                turn()
                if group then page[1], used = group, head_h end
            end
            page[#page + 1], used = row, used + row_h
        end
    end
    if page[1] then pages[#pages + 1] = page end
    return pages
end

return listing
