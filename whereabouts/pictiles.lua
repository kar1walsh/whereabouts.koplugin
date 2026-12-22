-- Map tiles cut from a book's map picture (see picgeo.lua for its coordinates).
-- The picture is decoded once, as greyscale, at most picgeo.MAX_SIDE px on its
-- longest side. Each 256 px tile is cut from it and scaled on its own, so no
-- enlarged copy of the whole picture is ever made. Tiles share the LRU cache of
-- tilesource.lua. KOReader modules are required lazily, so specs can load this.
local picgeo = require("whereabouts/picgeo")
local tilesource = require("whereabouts/tilesource")

local M = {}

local TILE = tilesource.TILE
local round = function(v) return math.floor(v + 0.5) end

-- The part of the picture (sx, sy, sw, sh in picture px) that tile (x, y) at zoom z
-- shows, and where in the tile it goes (dx, dy, dw, dh). nil: the tile is all margin.
function M.tile_rect(w, h, z, x, y)
    local side = TILE * 2 ^ z
    local k = side / math.max(w, h)
    local ox, oy = (side - w * k) / 2, (side - h * k) / 2
    local function span(t, o, len)
        local a, b = math.max(t * TILE, o), math.min(t * TILE + TILE, o + len * k)
        if b - a < 0.5 then return nil end
        local d, dl = round(a - t * TILE), math.max(1, round(b - a))
        local s = math.min(len - 1, math.floor((a - o) / k))
        return d, dl, s, math.max(1, math.min(len - s, round((b - a) / k)))
    end
    local dx, dw, sx, sw = span(x, ox, w)
    if not dx then return nil end
    local dy, dh, sy, sh = span(y, oy, h)
    if not dy then return nil end
    return { sx = sx, sy = sy, sw = sw, sh = sh, dx = dx, dy = dy, dw = dw, dh = dh }
end

local function default_decode(data)
    local Blitbuffer = require("ffi/blitbuffer")
    local RenderImage = require("ui/renderimage")
    local bb = RenderImage:renderImageData(data, #data)
    if not bb then return nil end
    if bb:getType() ~= Blitbuffer.TYPE_BB8 then
        local grey = Blitbuffer.new(bb:getWidth(), bb:getHeight(), Blitbuffer.TYPE_BB8)
        grey:blitFrom(bb)
        bb:free()
        bb = grey
    end
    return bb
end

local function default_scale(bb, w, h)
    return require("ui/renderimage"):scaleBlitBuffer(bb, w, h, false)
end

-- A copy of bb turned degree clockwise (KOReader's rotatedCopy turns the other way).
local function default_rotate(bb, degree)
    return bb:rotatedCopy((360 - degree) % 360)
end

local function default_make_tile(pic, r)
    local Blitbuffer = require("ffi/blitbuffer")
    local RenderImage = require("ui/renderimage")
    local crop = Blitbuffer.new(r.sw, r.sh, Blitbuffer.TYPE_BB8)
    crop:blitFrom(pic, 0, 0, r.sx, r.sy, r.sw, r.sh)
    local part = RenderImage:scaleBlitBuffer(crop, r.dw, r.dh) -- frees crop when it scales
    local tile = Blitbuffer.new(TILE, TILE, Blitbuffer.TYPE_BB8)
    tile:fill(Blitbuffer.COLOR_WHITE)
    tile:blitFrom(part, r.dx, r.dy, 0, 0, r.dw, r.dh)
    part:free()
    return tile
end

local P = setmetatable({}, { __index = tilesource.Cache })
P.__index = P

function P:_load(z, x, y)
    local r = M.tile_rect(self.w, self.h, z, x, y)
    return r and self.make_tile(self.picture, r) or nil
end

-- Every zoom is made from the picture itself.
function P:base_zoom(z) return z, 1 end

-- Frees the tiles and the picture.
function P:free()
    self:clear()
    if self.picture then self.picture:free() end
    self.picture = nil
end

-- args: data (the picture's bytes); decode(data) -> bb, scale(bb, w, h) -> new bb and
-- make_tile(picture, rect) -> 256 px bb and rotate(bb, degree) are for specs.
-- turn: 90, 180 or 270 shows the picture turned that far clockwise. Returns the source, or nil, "decode".
function M.new(args)
    local decode = args.decode or default_decode
    local ok, pic = pcall(decode, args.data)
    if not ok or not pic then return nil, "decode" end
    local w, h = pic:getWidth(), pic:getHeight()
    local long = math.max(w, h)
    if long > picgeo.MAX_SIDE then
        local f = picgeo.MAX_SIDE / long
        local nw, nh = round(w * f), round(h * f)
        local scaled = (args.scale or default_scale)(pic, nw, nh)
        if scaled ~= pic then pic:free() end
        pic, w, h = scaled, nw, nh
    end
    if args.turn == 90 or args.turn == 180 or args.turn == 270 then
        local ok_turn, turned = pcall(args.rotate or default_rotate, pic, args.turn)
        if ok_turn and turned then
            if turned ~= pic then pic:free() end
            pic, w, h = turned, turned:getWidth(), turned:getHeight()
        end
    end
    local min_z, max_z = picgeo.zooms(w, h)
    return setmetatable({
        picture = pic, w = w, h = h,
        make_tile = args.make_tile or default_make_tile,
        min_zoom = min_z, max_zoom = max_z,
        whole_view = true, -- a book's map opens showing all of it
        zoom_step = 1 / 3, -- a book's map zooms in thirds: one doubling is too big a jump
        capacity = args.capacity or tilesource.CACHE_SIZE,
        cache = {}, count = 0, tick = 0,
    }, P)
end

return M
