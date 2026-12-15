-- Reading the place names written on a book's map picture: the prompt, the
-- reply, and pinning the book's places at them (picgeo.lua for u, v). One
-- request per chosen map, sent with the picture. Pure Lua 5.1.
local json = require("json")

local bookdata = require("whereabouts/bookdata")

local maplabels = {}

maplabels.MAX_LABELS = 300
maplabels.MAX_TEXT = 120
maplabels.NEAR_STEP = 0.02 -- ring spacing round an anchor, as a share of the picture's longer side

-- Where the k-th place beside an anchor at (u, v) goes on a w x h picture: rings
-- round the anchor, 6 on the first, 12 on the second, and so on, so a busy
-- anchor gets a small cluster rather than a long row. Kept inside the picture.
function maplabels.beside(u, v, k, w, h)
    local ring, first = 1, 1
    while k >= first + 6 * ring do first, ring = first + 6 * ring, ring + 1 end
    local angle = 2 * math.pi * (k - first) / (6 * ring) + (ring % 2 == 0 and math.pi / (6 * ring) or 0)
    local long = math.max(w or 1, h or 1, 1)
    local r = maplabels.NEAR_STEP * ring * long
    local function clamp(x) return math.max(0, math.min(1, x)) end
    return clamp(u + r * math.cos(angle) / math.max(w or 1, 1)), clamp(v - r * math.sin(angle) / math.max(h or 1, 1))
end
maplabels.BAD_REPLY = "The reply could not be read."

function maplabels.prompt(names)
    local out = {
        "This picture is a map from a book. Read every place name written on it.",
        "For each name give \"label\", exactly as written, and \"box\", the box around the written name as [ymin,xmin,ymax,xmax] on a scale of 0 to 1000 of the picture's height and width.",
        "Give \"place\" as the name from the list below that the label stands for, or null when none is. Never give a position for a name that is not written on the map.",
        "Give \"title\" as the map's own title when one is printed on it, such as \"The South\", or null when there is none.",
        "Give \"turn\" as how many degrees the picture must be turned clockwise so that most of its place names read the normal way, left to right: 0, 90, 180 or 270. Give the boxes for the picture as it is, not turned.",
        "Reply with JSON only, no other text:",
        '{"title":"<printed title or null>","turn":0,"labels":[{"label":"<as written>","box":[ymin,xmin,ymax,xmax],"place":"<name from the list or null>"}]}',
        "",
        "The book's places:",
    }
    for _, name in ipairs(names) do out[#out + 1] = "- " .. name end
    return table.concat(out, "\n")
end

local function text_of(v)
    if type(v) ~= "string" then return nil end
    v = v:gsub("%s+", " "):gsub("^ ", ""):gsub(" $", "")
    if v == "" then return nil end
    return v:sub(1, maplabels.MAX_TEXT)
end

local function box_of(b)
    if type(b) ~= "table" or #b ~= 4 then return nil end
    for i = 1, 4 do
        if type(b[i]) ~= "number" or b[i] < 0 or b[i] > 1000 then return nil end
    end
    if b[1] >= b[3] or b[2] >= b[4] then return nil end
    return { b[1], b[2], b[3], b[4] }
end

-- { { label, box, place }, title = the map's printed title or nil } or nil, BAD_REPLY.
function maplabels.parse(text)
    local from = type(text) == "string" and text:find("{", 1, true)
    local to = from and text:match("^.*()}")
    local ok, reply = false, nil
    if to then ok, reply = pcall(json.decode, text:sub(from, to)) end
    if not ok or type(reply) ~= "table" or type(reply.labels) ~= "table" then return nil, maplabels.BAD_REPLY end
    local out = {}
    for _, l in ipairs(reply.labels) do
        if #out >= maplabels.MAX_LABELS then break end
        local label, box = type(l) == "table" and text_of(l.label), type(l) == "table" and box_of(l.box)
        if label and box then out[#out + 1] = { label = label, box = box, place = text_of(l.place) } end
    end
    out.title = text_of(reply.title)
    local t = reply.turn
    out.turn = (t == 90 or t == 180 or t == 270) and t or 0
    return out
end

-- u, v on the picture as stored -> u, v on it turned t degrees clockwise.
local function turned(u, v, t)
    if t == 90 then return 1 - v, u end
    if t == 180 then return 1 - u, 1 - v end
    if t == 270 then return v, 1 - u end
    return u, v
end

-- Pins the book's places at their labels on map id; others beside the anchor
-- the story puts them near, when that is on the same map. Other maps are left
-- as they are. fold_text: the pack's folding. Returns { on_map, near, off }.
function maplabels.apply(D, id, labels, fold_text)
    local map = bookdata.map(D, id)
    if not map then return { on_map = 0, near = 0, off = 0 } end
    bookdata.clear_spots(D, id)
    -- The map is shown turned as Gemini says, so its size swaps for a quarter turn.
    local t = labels and labels.turn or 0
    local w, h = map.w, map.h
    if map.turn == 90 or map.turn == 270 then w, h = h, w end
    if t == 90 or t == 270 then w, h = h, w end
    map.w, map.h, map.turn = w, h, t ~= 0 and t or nil
    -- A name made only of spaces and marks has no key: it never matches anything.
    local function key(s)
        local k = type(s) == "string" and (fold_text(s):gsub("[%s%p]", "")) or ""
        return k ~= "" and k or nil
    end
    local function lookup(t, k) if k then return t[k] end return nil end
    local places, by_key = {}, {}
    for k, p in pairs(D.places) do
        places[#places + 1] = k
        local kn, kq = key(p.name), key(p.norm)
        if kn then by_key[kn] = by_key[kn] or p end
        if kq then by_key[kq] = by_key[kq] or p end
    end
    table.sort(places)
    local spots = {} -- key of a written name -> { u, v }
    local n = { on_map = 0, near = 0, off = 0 }
    for _, l in ipairs(labels or {}) do
        local u, v = turned((l.box[2] + l.box[4]) / 2000, (l.box[1] + l.box[3]) / 2000, t)
        local spot = { u = u, v = v }
        local kl = key(l.label)
        if kl then spots[kl] = spots[kl] or spot end
        local p = lookup(by_key, key(l.place)) or lookup(by_key, kl)
        if p and not bookdata.spot(D, p, id) then
            bookdata.set_spot(p, id, u, v, "drawn")
            n.on_map = n.on_map + 1
            local kn = key(p.name)
            if kn then spots[kn] = spots[kn] or spot end
        end
    end
    local beside = {}
    for _, k in ipairs(places) do
        local p = D.places[k]
        if not bookdata.spot(D, p, id) then
            local ak = key(p.anchor)
            local anchor = lookup(by_key, ak)
            local a = anchor and bookdata.spot(D, anchor, id) or lookup(spots, ak)
            if a then
                beside[ak] = (beside[ak] or 0) + 1
                local bu, bv = maplabels.beside(a.u, a.v, beside[ak], map.w, map.h)
                bookdata.set_spot(p, id, bu, bv, "near")
                n.near = n.near + 1
            else
                n.off = n.off + 1
            end
        end
    end
    map.read = true
    return n
end

return maplabels
