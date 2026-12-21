-- The places collected from all the reader's books: cities, towns and countries,
-- and how often each book mentions them. Pure Lua 5.1; ui_collection.lua reads
-- and saves it. books[id] = { title, chapters, pos = { ch, off }, places =
-- { [place id] = { name, country, code (of the country), symbol, n, lat, lon, near
-- (true: about there), quote (a line of the book that names it; never sent to
-- another device) } } }.
local syncbox = require("whereabouts/syncbox")

local collection = {}

collection.SYMBOLS = { capital = true, city = true, town = true, country = true }

-- The same place in every book: its number in the offline map, or else its name
-- and country (one of Gemini's own).
local function id_of(place)
    if type(place.id) == "number" then return "g" .. place.id end
    return "n" .. (place.name or ""):lower() .. "|" .. (place.country or "")
end

-- The later of two positions in a book.
function collection.furthest(a, b)
    if not a then return b end
    if a.ch ~= b.ch then return a.ch > b.ch and a or b end
    return a.off >= b.off and a or b
end

-- Puts a book's places in, instead of what it had. pins: with symbol and count,
-- only those the reader has come to.
function collection.put(books, id, book, pins)
    local places = {}
    for _, pin in ipairs(pins) do
        local p, n = pin.place, pin.count or 0
        if n > 0 and collection.SYMBOLS[pin.symbol] and not p.fictional and not p.custom and p.lat then
            local key = id_of(p)
            local have = places[key]
            if have then have.n, have.quote = have.n + n, have.quote or pin.quote
            else 
                places[key] = { name = p.name, country = p.country_name, code = p.country, symbol = pin.symbol, n = n,
                    lat = p.lat, lon = p.lon, near = p.approximate and true or nil, quote = pin.quote }
            end
        end
    end
    books[id] = { title = book.title, chapters = book.chapters, pos = book.pos, places = places }
end

-- Puts what another device collected in books: of a book on both, the one read
-- further. Read equally far: theirs, unless ours changed since the two last met (mine:
-- the ids of those books, or true for all). So both end up with the same. True when
-- something came.
function collection.merge(books, theirs, mine)
    local came = false
    theirs = collection.without_quotes(theirs)
    for id, b in pairs(theirs) do
        local old = books[id]
        local take = not old or collection.furthest(old.pos, b.pos) ~= old.pos
        if old and not take and collection.furthest(b.pos, old.pos) == b.pos then
            take = mine ~= true and not (mine and mine[id])
                and syncbox.write(collection.without_quotes({ old })) ~= syncbox.write({ b })
        end
        if take then
            for key, p in pairs(old and old.places or {}) do
                if p.quote and b.places[key] then b.places[key].quote = p.quote end
            end
            books[id], came = b, true
        end
    end
    return came
end

-- books as they are sent to another device: without any of the books' text. What is not
-- a book is left out.
function collection.without_quotes(books)
    local out = {}
    for id, b in pairs(books) do
        if type(b) == "table" and type(b.pos) == "table" and type(b.places) == "table" then
            local copy, places = {}, {}
            for k, v in pairs(b) do copy[k] = v end
            for key, p in pairs(b.places) do
                places[key] = {}
                for k, v in pairs(p) do if k ~= "quote" then places[key][k] = v end end
            end
            copy.places = places
            out[id] = copy
        end
    end
    return out
end

-- Every place once, as pins for the map and the list: count is the total, books = { { id,
-- title, n, quote } }, the book with most mentions first.
function collection.pins(books)
    local by, out, ids = {}, {}, {}
    for id in pairs(books) do ids[#ids + 1] = id end
    table.sort(ids)
    for _, id in ipairs(ids) do
        for key, p in pairs(books[id].places or {}) do
            local pin = by[key]
            if not pin then
                pin = { label = p.name, symbol = p.symbol, count = 0, books = {},
                    place = { key = key, name = p.name, country_name = p.country, country = p.code,
                        lat = p.lat, lon = p.lon, approximate = p.near } }
                by[key], out[#out + 1] = pin, pin
            end
            pin.count = pin.count + p.n
            pin.books[#pin.books + 1] = { id = id, title = books[id].title, n = p.n, quote = p.quote }
        end
    end
    for _, pin in ipairs(out) do
        table.sort(pin.books, function(a, b)
            if a.n ~= b.n then return a.n > b.n end
            return (a.title or "") < (b.title or "")
        end)
    end
    table.sort(out, function(a, b) return a.place.key < b.place.key end)
    return out
end

-- Which of n places it is the turn of: every one once before any comes again, and the
-- next one is not its neighbour in the list.
function collection.turn(turn, n)
    if n < 2 then return n end
    local function gcd(a, b) while b > 0 do a, b = b, a % b end return a end
    local step = math.max(1, math.floor(n * 0.618))
    while gcd(step, n) ~= 1 do step = step + 1 end
    return turn * step % n + 1
end

return collection
