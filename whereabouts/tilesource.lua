-- Offline tile source over the pack's tiles.mbtiles (TMS rows, 256 px greyscale PNG).
-- KOReader's ui/renderimage is required lazily, only by the default decoder, so this module
-- loads in the spec harness.
local M = {}

M.TILE = 256
M.CACHE_SIZE = 64 -- default LRU capacity (tiles)
M.CLOSER = 4 -- zooms past the closest map, which is enlarged for them

local TILE_SQL = "SELECT tile_data FROM tiles WHERE zoom_level=? AND tile_column=? AND tile_row=?"

-- Tiles covering a w x h view centred on world pixel (center_px, center_py) at zoom z.
-- Returns { {x, y, dx, dy} }: x wrapped modulo 2^z, rows outside the world omitted,
-- dx/dy the screen position of the tile's top-left corner. nowrap: columns outside
-- the world are omitted too (a book's map picture is not repeated sideways).
function M.visible_tiles(center_px, center_py, w, h, z, nowrap)
    local n = 2 ^ z
    local size = M.TILE
    local left = math.floor(center_px - w / 2)
    local top = math.floor(center_py - h / 2)
    local out = {}
    for ty = math.floor(top / size), math.floor((top + h - 1) / size) do
        if ty >= 0 and ty < n then
            for tx = math.floor(left / size), math.floor((left + w - 1) / size) do
                if not nowrap or (tx >= 0 and tx < n) then out[#out + 1] = { x = tx % n, y = ty, dx = tx * size - left, dy = ty * size - top } end
            end
        end
    end
    return out
end

local function default_decode(data)
    local RenderImage = require("ui/renderimage")
    return RenderImage:renderImageData(data, #data)
end

local T = {}
T.__index = T
M.Cache = T -- the tile cache, for other sources (pictiles.lua)

-- Upper bound on the tiles visible_tiles returns for a w x h view.
function M.max_visible(w, h)
    return (math.ceil(w / M.TILE) + 1) * (math.ceil(h / M.TILE) + 1)
end

-- decode(png_bytes) -> bb (for specs) defaults to KOReader's RenderImage. opts.capacity: LRU size (default 64).
function M.new(P, decode, opts)
    local m = P.manifest
    opts = opts or {}
    return setmetatable({
        db = P.tiles_db,
        decode = decode or default_decode,
        tile_size = m.tile_size or M.TILE,
        pack_max_zoom = m.max_zoom,
        min_zoom = m.min_zoom or 0,
        max_zoom = m.max_zoom + M.CLOSER,
        zoom_step = 1 / 3, -- for the buttons: one doubling is too big a jump
        capacity = opts.capacity or M.CACHE_SIZE,
        cache = {}, -- key -> { bb = bb | false, tick = n }
        count = 0,
        tick = 0,
    }, T)
end

-- The zoom whose tiles show zoom z, and how much they are enlarged for it.
function T:base_zoom(z)
    local base = math.min(self.pack_max_zoom, math.floor(z))
    return base, 2 ^ (z - base)
end

-- PNG bytes of tile (z, x, y), or nil if absent or the database errors (blank tile).
function T:png(z, x, y)
    local ok, rows = pcall(self.db.rows, self.db, TILE_SQL, z, x, 2 ^ z - 1 - y)
    if not ok or not rows[1] then return nil end
    return rows[1].tile_data
end

local function free_bb(bb)
    if bb then bb:free() end
end

function T:_put(key, bb)
    if self.count >= self.capacity then
        local old_key, old_tick
        for k, e in pairs(self.cache) do
            if not old_tick or e.tick < old_tick then old_key, old_tick = k, e.tick end
        end
        free_bb(self.cache[old_key].bb)
        self.cache[old_key] = nil
        self.count = self.count - 1
    end
    self.tick = self.tick + 1
    self.cache[key] = { bb = bb, tick = self.tick }
    self.count = self.count + 1
end

function T:_load(z, x, y)
    local data = self:png(z, x, y)
    return data and self.decode(data) or nil
end

-- Decoded tile as a BlitBuffer (owned by the cache: do not free), or nil.
function T:tile(z, x, y)
    if z < self.min_zoom or z > (self.pack_max_zoom or self.max_zoom) then return nil end
    local key = z .. "/" .. x .. "/" .. y
    local e = self.cache[key]
    if e then
        self.tick = self.tick + 1
        e.tick = self.tick
        return e.bb or nil
    end
    local bb = self:_load(z, x, y) or false
    self:_put(key, bb)
    return bb or nil
end

-- Raises the LRU capacity to at least n (never shrinks it).
function T:ensure_capacity(n)
    if n > self.capacity then self.capacity = n end
end

-- Frees every cached BlitBuffer.
function T:clear()
    for _, e in pairs(self.cache) do free_bb(e.bb) end
    self.cache = {}
    self.count = 0
end

return M
