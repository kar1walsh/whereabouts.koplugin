-- Web Mercator maths, great-circle distance and fit-to-view. Pure Lua 5.1.
local geo = {}

geo.MAX_LAT = 85.0511
geo.TILE = 256

local pi, rad, deg = math.pi, math.rad, math.deg

local function world(z)
    return geo.TILE * 2 ^ z
end

local function clamp_lat(lat)
    if lat > geo.MAX_LAT then return geo.MAX_LAT end
    if lat < -geo.MAX_LAT then return -geo.MAX_LAT end
    return lat
end

function geo.project(lon, lat, z)
    local w = world(z)
    local s = math.sin(rad(clamp_lat(lat)))
    local px = (lon + 180) / 360 * w
    local py = (0.5 - math.log((1 + s) / (1 - s)) / (4 * pi)) * w
    return px, py
end

function geo.unproject(px, py, z)
    local w = world(z)
    local lon = px / w * 360 - 180
    local t = pi * (1 - 2 * py / w)
    local lat = deg(math.atan((math.exp(t) - math.exp(-t)) / 2))
    return lon, lat
end

function geo.wrap_x(px, z)
    local w = world(z)
    return px - math.floor(px / w) * w
end

function geo.distance_km(lat1, lon1, lat2, lon2)
    local p1, p2 = rad(lat1), rad(lat2)
    local dp, dl = p2 - p1, rad(lon2 - lon1)
    local a = math.sin(dp / 2) ^ 2 + math.cos(p1) * math.cos(p2) * math.sin(dl / 2) ^ 2
    if a > 1 then a = 1 end
    return 6371.0088 * 2 * math.atan2(math.sqrt(a), math.sqrt(1 - a))
end

-- Kilometres per pixel at a latitude.
function geo.km_per_px(lat, z)
    return 2 * pi * 6371.0088 * math.cos(rad(clamp_lat(lat))) / world(z)
end

-- The longest of 1, 2, 5, 10, 20, 50 and so on that is no longer than max.
function geo.round_length(max)
    local ten = 10 ^ math.floor(math.log(max) / math.log(10) + 1e-9)
    for _, n in ipairs({ 5, 2 }) do
        if n * ten <= max * (1 + 1e-9) then return n * ten end
    end
    return ten
end

-- Shortest longitude arc containing all points: returns start_lon, span (degrees).
local function lon_arc(points)
    local lons = {}
    for i, p in ipairs(points) do
        lons[i] = ((p.lon + 180) % 360) - 180
    end
    table.sort(lons)
    local n = #lons
    -- Largest gap between consecutive longitudes (circularly) is left empty.
    local best_gap, best_i = lons[1] + 360 - lons[n], n
    for i = 1, n - 1 do
        local gap = lons[i + 1] - lons[i]
        if gap > best_gap then best_gap, best_i = gap, i end
    end
    local start = lons[best_i % n + 1]
    return start, 360 - best_gap
end

function geo.fit(points, w, h, min_z, max_z, pad_px)
    local start, span = lon_arc(points)
    local min_lat, max_lat = 90, -90
    for _, p in ipairs(points) do
        local lat = clamp_lat(p.lat)
        if lat < min_lat then min_lat = lat end
        if lat > max_lat then max_lat = lat end
    end
    local center_lon = start + span / 2
    if center_lon > 180 then center_lon = center_lon - 360 end

    if #points == 1 then
        local z = math.min(6, max_z)
        return points[1].lon, points[1].lat, z
    end

    local avail_w, avail_h = w - 2 * pad_px, h - 2 * pad_px
    local z = min_z
    for cand = max_z, min_z, -1 do
        local _, y_top = geo.project(0, max_lat, cand)
        local _, y_bot = geo.project(0, min_lat, cand)
        if span / 360 * world(cand) <= avail_w and (y_bot - y_top) <= avail_h then
            z = cand
            break
        end
    end
    local _, y_top = geo.project(0, max_lat, z)
    local _, y_bot = geo.project(0, min_lat, z)
    local _, center_lat = geo.unproject(0, (y_top + y_bot) / 2, z)
    return center_lon, center_lat, z
end

return geo
