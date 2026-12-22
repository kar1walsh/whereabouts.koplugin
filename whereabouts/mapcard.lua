-- The card on a map that says which place it is at, with a line of the book it is in: on the
-- sleep screen, and in My Atlas while its places are shuffled. Device-only.
local Blitbuffer = require("ffi/blitbuffer")
local Device = require("device")
local Font = require("ui/font")
local TextWidget = require("ui/widget/textwidget")
local Screen = Device.screen

local SOLID = 0.85 -- how much of the map it hides

local mapcard = {}

-- Paints it at the bottom of a map w by map_h, pad from its edge. caption: a text, or what
-- Whereabouts:atlasCaption gives. Returns where it is.
function mapcard.paint(bb, caption, w, map_h, pad)
    local room = w - 4 * pad
    if type(caption) == "string" then caption = { false, false, caption } end
    local parts, cw, ch = {}, 0, 0
    local function add(widget)
        local size = widget:getSize()
        parts[#parts + 1], cw, ch = { widget = widget, w = size.w, h = size.h }, math.max(cw, size.w), ch + size.h
    end
    if caption[1] then add(TextWidget:new{ text = caption[1], face = Font:getFace("cfont", 17), bold = true, max_width = room }) end
    if caption[2] then
        local face, text = Font:getFace("noto/NotoSans-Italic.ttf", 14), "“" .. caption[2] .. "”"
        local one = TextWidget:new{ text = text, face = face }
        if one:getSize().w <= room then add(one)
        else
            one:free()
            add(require("ui/widget/textboxwidget"):new{ text = text, face = face, width = room, alignment = "center",
                line_height = 0.15 })
        end
    end
    add(TextWidget:new{ text = caption[3], face = Font:getFace("cfont", 15), max_width = room })
    local edge = Screen:scaleBySize(6)
    local bw, bh = cw + 2 * pad, ch + 2 * edge
    local bx, by = math.floor((w - bw) / 2), map_h - bh - pad
    -- The map shows through a little: white is laid over it, not put in its place.
    local card = Blitbuffer.new(bw, bh, bb:getType())
    card:blitFrom(bb, 0, 0, bx, by, bw, bh)
    card:paintRoundedRect(0, 0, bw, bh, Blitbuffer.COLOR_WHITE, edge)
    bb:addblitFrom(card, bx, by, 0, 0, bw, bh, SOLID)
    card:free()
    bb:paintBorder(bx, by, bw, bh, Screen:scaleBySize(1), Blitbuffer.COLOR_BLACK, edge)
    -- Text of more lines comes with a white ground of its own, so only its ink is put on.
    local ink, y = Blitbuffer.new(bw, ch, Blitbuffer.TYPE_BB8), 0
    ink:fill(Blitbuffer.COLOR_WHITE)
    for _i, p in ipairs(parts) do
        p.widget:paintTo(ink, math.floor((bw - p.w) / 2), y)
        p.widget:free()
        y = y + p.h
    end
    ink:invertRect(0, 0, bw, ch)
    bb:colorblitFrom(ink, bx, by + edge, 0, 0, bw, ch, Blitbuffer.COLOR_BLACK)
    ink:free()
    return { x = bx, y = by, w = bw, h = bh }
end

return mapcard
