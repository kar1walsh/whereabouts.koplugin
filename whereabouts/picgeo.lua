-- A book's map picture as a little world of its own. Places on it have (u, v):
-- fractions of the picture's width and height from its top-left corner. They are
-- turned into the longitude and latitude that put them there on the 256 px world
-- square at zoom 0, with the picture centred and fitted in that square, so pins,
-- fitting and views work as on the world map. Pure Lua 5.1.
local geo = require("whereabouts/geo")

local picgeo = {}

picgeo.MAX_SIDE = 2048 -- longest side a picture is decoded at
picgeo.MAX_ZOOM = 4

-- Top-left corner and scale of the picture on the zoom 0 square.
local function frame(w, h)
    local side = math.max(w, h)
    local s = geo.TILE / side
    return (side - w) / 2 * s, (side - h) / 2 * s, w * s, h * s
end

function picgeo.to_lonlat(u, v, w, h)
    local x0, y0, pw, ph = frame(w, h)
    return geo.unproject(x0 + u * pw, y0 + v * ph, 0)
end

function picgeo.to_uv(lon, lat, w, h)
    local x0, y0, pw, ph = frame(w, h)
    local x, y = geo.project(lon, lat, 0)
    return (x - x0) / pw, (y - y0) / ph
end

-- Zoom levels for a w x h picture: up to its own size (capped), plus one of overzoom.
function picgeo.zooms(w, h)
    local side = math.min(math.max(w, h), picgeo.MAX_SIDE)
    local z = math.max(0, math.ceil(math.log(side / geo.TILE) / math.log(2) - 1e-9))
    return 0, math.min(z + 1, picgeo.MAX_ZOOM)
end

-- The zoom at which a w x h picture fills a screen_w x screen_h map area edge
-- to edge (its width or its height, whichever meets the screen first), within
-- min_z and max_z.
function picgeo.whole_zoom(w, h, screen_w, screen_h, min_z, max_z)
    local long = math.max(w, h, 1)
    local room = math.min(screen_w * long / (geo.TILE * math.max(w, 1)), screen_h * long / (geo.TILE * math.max(h, 1)))
    local z = room > 0 and math.log(room) / math.log(2) or min_z
    return math.max(min_z, math.min(max_z, z))
end

return picgeo
