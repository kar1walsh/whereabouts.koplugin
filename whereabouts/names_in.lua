-- Finds names in a text as they are written there. Pure Lua 5.1.
local names_in = {}

-- By its first byte. Quotation marks and dashes (U+00xx, U+2xxx) are not letters,
-- and Chinese and the like do not count: they have no spaces between words.
local function letter(b)
    return b and (b >= 48 and b <= 57 or b >= 65 and b <= 90 or b >= 97 and b <= 122 or b >= 195 and b <= 225) or false
end

-- Whether a name in text stands on its own there: no letter or digit against it.
local function alone(text, from, to)
    if letter(text:byte(to + 1)) then return false end
    local i = from - 1
    while i > 1 and text:byte(i) >= 128 and text:byte(i) < 192 do i = i - 1 end
    return i < 1 or not letter(text:byte(i))
end

function names_in.one_spaced(s)
    return (s:gsub("\194\160", " "):gsub("%s+", " "))
end

-- Where names stand in text (both one_spaced), in order: { { name, from, to } }.
function names_in.find(text, names)
    -- Longest first: "Quang Tri City" is not also "Quang Tri".
    local sorted, out = {}, {}
    for _, name in ipairs(names) do
        if name ~= "" then sorted[#sorted + 1] = name end -- it would be found everywhere, for ever
    end
    table.sort(sorted, function(a, b)
        if #a ~= #b then return #a > #b end
        return a < b
    end)
    local taken = {} -- every byte of a name found so far
    for _, name in ipairs(sorted) do
        local from, to = text:find(name, 1, true)
        while from do
            local free = alone(text, from, to) and not taken[from] and not taken[to]
            if free then
                for i = from, to do taken[i] = true end
                out[#out + 1] = { name = name, from = from, to = to }
            end
            from, to = text:find(name, to + 1, true)
        end
    end
    table.sort(out, function(a, b) return a.from < b.from end)
    return out
end

return names_in
