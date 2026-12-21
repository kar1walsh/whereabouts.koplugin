-- The pictures in an EPUB, likely maps first, then in reading order.
-- read(path) -> string|nil reads a file inside the book (on the device,
-- document:getDocumentFileContent). Nothing is decoded here. Pure Lua 5.1.
local bookpics = {}

bookpics.MIN_BYTES = 15000 -- smaller pictures are buttons, ornaments and initials
bookpics.NEAR = 300        -- characters of text either side of a picture

local MAP_WORDS = { "map", "maps", "chart", "charts", "plan" }
local TEXT_WORDS = { "map", "maps", "chart" }

local function unescape(s)
    s = s:gsub("%%(%x%x)", function(h) return string.char(tonumber(h, 16)) end)
    return (s:gsub("&amp;", "&"))
end

-- path of href, relative to the file at base.
function bookpics.resolve(base, href)
    href = unescape((href:gsub("[#?].*$", "")))
    local parts = {}
    for p in (base:match("^(.*)/") or ""):gmatch("[^/]+") do parts[#parts + 1] = p end
    for p in href:gmatch("[^/]+") do
        if p == ".." then parts[#parts] = nil
        elseif p ~= "." then parts[#parts + 1] = p end
    end
    return table.concat(parts, "/")
end

local function has_word(text, words)
    text = " " .. text:lower():gsub("[^%a]", " ") .. " "
    for _, w in ipairs(words) do
        if text:find(" " .. w .. " ", 1, true) then return true end
    end
    return false
end

-- 3 when the file name says map, chart or plan.
function bookpics.name_score(path)
    local name = path:match("([^/]*)$"):gsub("%.%w+$", "")
    return has_word(name, MAP_WORDS) and 3 or 0
end

-- Captions that say nothing about which map it is.
local GENERIC = { art = true, image = true, img = true, picture = true, pic = true, illustration = true,
    figure = true, fig = true, map = true, photo = true, graphic = true, cover = true, plate = true }

-- A picture's caption fit to name its map, or nil.
function bookpics.useful_title(alt)
    if type(alt) ~= "string" then return nil end
    alt = alt:match("^%s*(.-)%s*$")
    -- Project Gutenberg starts its captions with "Illustration:".
    alt = alt:gsub("^[Ii]llustration:%s*", "")
    if alt == "" or GENERIC[alt:lower()] or alt:find("%.%a%a%a%a?$") then return nil end
    -- A description of the picture, not a name for it.
    if #alt > 50 or alt:find("[%.!?]%s") then return nil end
    -- A code ("0028m", "Fig 3"): no word of three letters or more besides "fig".
    local named = false
    for word in alt:gmatch("%a+") do
        if #word >= 3 and word:lower() ~= "fig" then named = true end
    end
    if not named then return nil end
    return alt
end

function bookpics.big_enough(bytes)
    return type(bytes) == "string" and #bytes >= bookpics.MIN_BYTES
end

local function attr(tag, name)
    return tag:match("[%s]" .. name .. '%s*=%s*"([^"]*)"') or tag:match("[%s]" .. name .. "%s*=%s*'([^']*)'")
end

local function plain(html)
    return (html:gsub("<[^>]*>", " "):gsub("&%a+;", " "):gsub("%s+", " "))
end

local function list(read)
    local container = read("META-INF/container.xml")
    local opf_path = container and container:match('full%-path%s*=%s*"([^"]+)"')
    local opf = opf_path and read(opf_path)
    if not opf then return {} end
    local items, images, order = {}, {}, {}
    -- The cover, as the book names it: never its map, so shown last.
    local cover_id
    for tag in opf:gmatch("<meta%s[^>]*>") do
        if attr(tag, "name") == "cover" then cover_id = attr(tag, "content") end
    end
    for tag in opf:gmatch("<item%s[^>]*>") do
        local id, href, mt = attr(tag, "id"), attr(tag, "href"), attr(tag, "media%-type")
        if id and href then
            local path = bookpics.resolve(opf_path, href)
            items[id] = path
            if mt and mt:match("^image/") then
                local props = attr(tag, "properties") or ""
                local cover = id == cover_id or props:find("cover%-image") ~= nil
                    or (path:match("([^/]*)$") or ""):lower():find("^cover") ~= nil
                images[path] = { path = path, score = bookpics.name_score(path), alt = nil, cover = cover }
                order[#order + 1] = path
            end
        end
    end
    local seen, n = {}, 0
    for idref in opf:gmatch("<itemref%s[^>]*idref%s*=%s*[\"']([^\"']+)") do
        local doc_path = items[idref]
        local ok, html = pcall(read, doc_path)
        if doc_path and ok and type(html) == "string" then
            for from, tag, to in html:gmatch("()(<[iI][mM][aA]?[gG][eE]?%s[^>]*>)()") do
                local src = attr(tag, "src") or attr(tag, "xlink:href") or attr(tag, "href")
                local pic = src and images[bookpics.resolve(doc_path, src)]
                if pic then
                    local alt = attr(tag, "alt")
                    if alt and alt ~= "" and not pic.alt then pic.alt = alt end
                    local near = plain(html:sub(math.max(1, from - bookpics.NEAR * 3), from - 1)):sub(-bookpics.NEAR)
                        .. " " .. plain(html:sub(to, to + bookpics.NEAR * 3)):sub(1, bookpics.NEAR)
                    local score = bookpics.name_score(pic.path)
                    if alt and has_word(alt, MAP_WORDS) then score = 3 end
                    if score == 0 and has_word(near, TEXT_WORDS) then score = 1 end
                    pic.score = math.max(pic.score, score)
                    if not seen[pic.path] then
                        n = n + 1
                        seen[pic.path] = n
                    end
                end
            end
        end
    end
    local out = {}
    for i, path in ipairs(order) do
        local pic = images[path]
        pic.rank = seen[path] or (100000 + i) -- pictures no chapter shows come last
        out[#out + 1] = pic
    end
    table.sort(out, function(a, b)
        if a.cover ~= b.cover then return b.cover end
        if a.score ~= b.score then return a.score > b.score end
        return a.rank < b.rank
    end)
    for _, pic in ipairs(out) do pic.rank, pic.cover = nil, nil end
    return out
end

-- { { path, score, alt } }, likely maps first (score 3: the name or description
-- says so; 1: the text beside it mentions a map), then in reading order. {} when
-- the book cannot be read.
function bookpics.list(read)
    local ok, out = pcall(list, function(path)
        if not path then return nil end
        local data = read(path)
        return type(data) == "string" and data or nil
    end)
    return ok and out or {}
end

return bookpics
