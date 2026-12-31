-- The place card and its actions (change place, mark as fictional or
-- approximate, remove), and adding a place by holding the map. KOReader-facing:
-- installed into Whereabouts by main.lua; device-only, so specs reach it
-- through the stubbed flow spec.
local ButtonDialog = require("ui/widget/buttondialog")
local InfoMessage = require("ui/widget/infomessage")
local InputDialog = require("ui/widget/inputdialog")
local UIManager = require("ui/uimanager")
local T = require("ffi/util").template
local _ = require("gettext")
local bookmap = require("whereabouts/bookmap")
local N_ = _.ngettext

local bookdata = require("whereabouts/bookdata")
local matcher = require("whereabouts/matcher")
local matter = require("whereabouts/matter")
local sentence = require("whereabouts/sentence")
local symbols = require("whereabouts/symbols")
local viewmodel = require("whereabouts/viewmodel")


local function info(text)
    UIManager:show(InfoMessage:new{ text = text })
end

local function trimmed(s)
    return ((s or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

local function trimmed_lower(s)
    return trimmed(s):lower()
end

-- The non-empty strings among ..., joined with sep (nil parts are skipped).
local function join(sep, ...)
    local out = {}
    for i = 1, select("#", ...) do
        local s = select(i, ...)
        if s and s ~= "" then out[#out + 1] = s end
    end
    return table.concat(out, sep)
end

-- One button per row; each closes `dialog_ref()` first, then runs its action.
local function rows_closing(dialog_ref, list)
    local rows = {}
    for i, b in ipairs(list) do
        rows[i] = { {
            text = b.text,
            callback = function()
                UIManager:close(dialog_ref())
                if b.callback then b.callback() end
            end,
        } }
    end
    return rows
end

-- An InputDialog with Cancel and ok_text; on_ok(text) runs after it closes,
-- unless the trimmed text is empty (the dialog then stays open). other: an
-- optional middle button { text, on_ok } that works the same way.
local function ask(title, ok_text, on_ok, other)
    local dialog
    local function answer(act)
        return function()
            local text = trimmed(dialog:getInputText())
            if text == "" then return end
            UIManager:close(dialog)
            act(text)
        end
    end
    local row = {
        {
            text = _("Cancel"),
            id = "close",
            callback = function() UIManager:close(dialog) end,
        },
        { text = ok_text, is_enter_default = true, callback = answer(on_ok) },
    }
    if other then table.insert(row, 2, { text = other.text, callback = answer(other.on_ok) }) end
    dialog = InputDialog:new{ title = title, input = "", buttons = { row } }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

-- Other names for a country that are no older than its own.
local STILL_USED = { america = true, states = true, britain = true, ["great britain"] = true,
    england = true, scotland = true, wales = true, holland = true }

-- The same name spelt a little differently: "Dalat" and "Đà Lạt", "Macao" and "Macau".
local function same_spelling(a, b)
    a, b = a:gsub("[^%w]", ""), b:gsub("[^%w]", "")
    local row = {}
    for j = 0, #b do row[j] = j end
    for i = 1, #a do
        local corner
        corner, row[0] = row[0], i
        for j = 1, #b do
            local up = row[j]
            row[j] = math.min(up + 1, row[j - 1] + 1, corner + (a:byte(i) == b:byte(j) and 0 or 1))
            corner = up
        end
    end
    return row[#b] <= math.max(1, math.floor(math.max(#a, #b) / 4))
end

return {
    install = function(Whereabouts)
        -- The map has the book's own name; this is what the place is called today, when the book has another name
        -- for it ("Constantinople"). nil when it is the same or only a longer or shorter one,
        -- for a building, a mountain or a wide region, and where the scan was not sure which place it is.
        function Whereabouts:todaysName(pin)
            local now = pin.place.name
            if not now or pin.place.fictional or pin.place.approximate then return nil end
            if pin.symbol == "other" or pin.symbol == "historic" then return nil end
            local kind = pin.place.kind
            if kind == "mountain" or kind == "pass" or pin.symbol == "region" and kind ~= "island" then return nil end
            local label = trimmed(pin.label)
            if label == label:upper() then return nil end -- "U.S."
            local fold = self.pack and self.pack.fold.fold or string.lower
            -- Vietnamese names in the map have an Icelandic letter for their D.
            local a, b = fold(label):gsub("^the ", ""), fold((now:gsub("\195\144", "D")))
            if a == "" or STILL_USED[a] or a:find(b, 1, true) or b:find(a, 1, true) or same_spelling(a, b) then return nil end
            return now
        end

        -- Where a place is, without the name the book uses, and a note when that is
        -- only approximate (or nil).
        function Whereabouts:whereText(pin)
            local place = pin.place
            -- On the book's map a fictional place is where the map draws it: the
            -- real place it was pinned near on the world map means nothing there.
            local D = self:getBook()
            local in_use = not place.on_book_map and self:mapInUse(D)
            local spot = in_use and in_use ~= bookmap.WORLD and bookdata.spot(D, place, in_use)
            local on_book = place.on_book_map or place.fictional and spot
            local where, seen = {}, { [trimmed_lower(pin.label)] = true }
            local parts = { place.name or "", place.admin1 or "", place.country_name or "" }
            if on_book and place.fictional then parts = { place.name or "" } end
            for _i, s in ipairs(parts) do
                if s ~= "" and not seen[trimmed_lower(s)] then
                    seen[trimmed_lower(s)] = true
                    where[#where + 1] = s
                end
            end
            local today = not on_book and self:todaysName(pin)
            if today and where[1] == today then where[1] = T(_("Today: %1"), today) end
            local note
            if on_book then
                -- Placed on the book's own map: by its label, or beside a place it is near.
                local anchor = place.anchor
                -- A pin copy carries approximate for the book's map; a saved place's
                -- approximate is about the world map, so its on_map says instead.
                local near = place.on_book_map and place.approximate or spot and spot.how == "near"
                note = not near and _("On the book's map")
                    or anchor and anchor ~= "" and T(_("Not drawn on the map: shown near %1"), anchor)
                    or _("Not drawn on the map: shown near where the book puts it")
            elseif place.invented and place.lat == nil then
                note = bookmap.active(D) and _("Not on the book's map") or _("Fictional place: not on the world map")
            elseif place.fictional then
                local anchor = place.anchor -- the anchor's name
                note = anchor and anchor ~= "" and T(_("Fictional place, shown near %1"), anchor) or _("Fictional place")
            elseif place.ai or place.approximate then
                note = _("Approximate location")
            end
            if pin.offline then note = join(" · ", _("Offline match, not checked by Gemini"), note) end
            return table.concat(where, ", "), note
        end

        -- What the card says: the name, where it is, a line when that is only
        -- approximate, a quote, and how often and where first it is mentioned.
        -- The whole sentence of the book that the quote of details (see viewmodel) is from.
        -- The quote itself when the book has it no longer, or the sentence goes on past the
        -- page with the spoiler guard on.
        function Whereabouts:wholeSentence(details, at)
            if not details.quote or not details.quote_off then return details.quote end
            local ok, found = pcall(function()
                local limit = at.guard and at.pos and at.pos.ch == details.quote_ch and at.pos.off or nil
                return sentence.around(self:chapters():chapter_text(details.quote_ch), details.quote, details.quote_off, nil, limit)
            end)
            return ok and found or details.quote
        end

        function Whereabouts:placeCardText(pin)
            local place = pin.place
            local where, note = self:whereText(pin)
            local top = join("\n", trimmed(pin.label), where, note)
            local view = self.view or {}
            local at = view.at or self:at(view.pos)
            local details = viewmodel.details(place.key, viewmodel.visible(self:getBook(), at), at)
            local count = pin.count or 0
            local number = details.ch and matter.chapter_number(self:chapters():title(details.ch))
            local chapter = number and T(_("Chapter %1"), number) or details.ch and self:chapterName(details.ch)
            return join("\n\n", top, details.quote and "“" .. self:wholeSentence(details, at) .. "”",
                join(" · ", count > 0 and (count == 1 and _("Mentioned once") or T(N_("Mentioned %1 time", "Mentioned %1 times", count), count)),
                    chapter and T(_("First in %1"), chapter)))
        end

        function Whereabouts:showPlaceCard(pin)
            local card
            local function button(text, fn)
                return { text = text, callback = function()
                    UIManager:close(card)
                    if fn then fn() end
                end }
            end
            local row = { button(_("Edit"), function() self:guarded("editPlace", pin) end), button(_("Close")) }
            -- Show on Map opened it without adding it to the book.
            local found = self.view and self.view.key == pin.place.key and self.view.found
            if found then
                table.insert(row, 1, button(_("Add to Book"), function() self:guarded("addFound", found) end))
            end
            local buttons = { row }
            -- The other maps that have this place: the same place, highlighted, on that map.
            local D = self:getBook()
            local saved = D.places[pin.place.key] or pin.place
            local shown = pin.place.map or self:mapInUse(D)
            local titles = { [bookmap.WORLD] = _("World Map") }
            for i, m in ipairs(bookdata.maps(D)) do titles[m.id] = self:mapTitle(m, i) end
            local others = 0
            for _i, id in ipairs(bookmap.maps_of(D, saved)) do
                if id ~= shown and others < 3 then
                    others = others + 1
                    table.insert(buttons, others, { button(T(_("Show on %1"), titles[id]), function()
                        self:guarded("reopenMap", id, { key = saved.key, place = saved, label = pin.label })
                    end) })
                end
            end
            if (pin.count or 0) > 0 and self:canListMentions() then
                table.insert(buttons, 1, { button(_("List of Mentions"), function() self:guarded("showMentions", pin) end) })
            end
            card = ButtonDialog:new{
                title = self:placeCardText(pin),
                title_align = "left",
                buttons = buttons,
            }
            UIManager:show(card)
        end

        function Whereabouts:editPlace(pin)
            local box
            local list = {
                { text = _("Change Place"), callback = function() self:guarded("changePlace", pin) end },
                { text = _("Mark as Fictional…"), callback = function() self:guarded("markFictional", pin) end },
                { text = _("Remove from This Book"), callback = function() self:guarded("removePinPlace", pin) end },
                { text = _("Cancel") },
            }
            if pin.can_change_symbol then
                table.insert(list, 2, { text = _("Change Symbol…"), callback = function() self:guarded("chooseSymbol", pin) end })
            end
            local key, D = pin.place.key, self:getBook()
            if D.places[key] then
                local hidden = bookdata.is_hidden(D, key)
                table.insert(list, #list - 1, { text = hidden and _("Show on Map Again") or _("Hide from Map"),
                    callback = function() self:guarded("hidePlace", key, not hidden) end })
            end
            box = ButtonDialog:new{
                title = pin.label or pin.place.name,
                buttons = rows_closing(function() return box end, list),
            }
            UIManager:show(box)
        end

        -- For a place that does not matter to the story: off every view of the map and
        -- the sleep screen, but still in the list, where it can be shown again.
        function Whereabouts:hidePlace(key, hidden)
            bookdata.set_hidden(self:getBook(), key, hidden)
            self:editDone(key, not hidden and key or nil, false)
        end

        -- A place the map shows as Other: the reader picks the symbol it gets instead.
        -- Kept with the book, so a new scan keeps it.
        function Whereabouts:chooseSymbol(pin)
            local names = { capital = _("Capital"), city = _("City"), town = _("Town"), nature = _("Nature"),
                historic = _("Historic"), river = _("River"), other = _("Other") }
            local key = pin.place.key
            local box
            local list = {}
            for _i, sort in ipairs(symbols.ORDER) do
                list[#list + 1] = { text = names[sort] .. (pin.symbol == sort and "  ✓" or ""), callback = function()
                    local D = self:getBook()
                    D.edits.symbols = D.edits.symbols or {}
                    D.edits.symbols[key] = sort ~= "other" and sort or nil
                    self:editDone(key, key, false)
                end }
            end
            list[#list + 1] = { text = _("Cancel") }
            box = ButtonDialog:new{
                title = T(_("Symbol for %1"), pin.label or pin.place.name),
                buttons = rows_closing(function() return box end, list),
            }
            UIManager:show(box)
        end

        -- After a hand edit of the place old_key (now new_key, or nil when
        -- removed): saves, then refreshes the open map in place. A Show on
        -- map view follows the place, or closes when it is gone.
        function Whereabouts:editDone(old_key, new_key, refit)
            self.book_dirty = true
            self:saveBook()
            -- A map opened by Show on Map keeps following the place, or forgets it when removed.
            local view = self.view
            if view and view.key == old_key then
                view.key, view.found = new_key, nil
                if not new_key then view.place = nil end
            end
            self:refreshView(refit)
        end

        function Whereabouts:labelNorm(pin)
            return self.pack.fold.fold(pin.label or pin.place.name or "")
        end

        -- The place's confirmed names: Gemini's, the reader's own, and the pin's
        -- label. Not the offline guesses: the reader cannot see those here.
        function Whereabouts:pinNorms(D, pin)
            local key, seen, out = pin.place.key, {}, {}
            local function add(n)
                if n and n ~= "" and not seen[n] then
                    seen[n] = true
                    out[#out + 1] = n
                end
            end
            for _i, m in ipairs(D.mentions) do
                if m.key == key and bookdata.layer(m) == "ai" then add(m.norm) end
            end
            local chosen = {}
            for n in pairs(D.edits.chosen) do
                if D.edits.resolved[n] == key then chosen[#chosen + 1] = n end
            end
            table.sort(chosen)
            for _i, n in ipairs(chosen) do add(n) end
            if #out == 0 then add(self:labelNorm(pin)) end
            return out
        end

        -- The norms of the place's mentions visible now (spoiler guard), in
        -- first-mention order, then (with_label true, or when there are none)
        -- the folded pin label: never a name from later in the book.
        function Whereabouts:readNorms(D, pin, with_label)
            local key = pin.place.key
            local seen, out = {}, {}
            local function add(n)
                if n and n ~= "" and not seen[n] then
                    seen[n] = true
                    out[#out + 1] = n
                end
            end
            for _i, m in ipairs(viewmodel.visible(D, self:at())) do
                if m.key == key then add(m.norm) end
            end
            if with_label or #out == 0 then add(self:labelNorm(pin)) end
            return out
        end

        -- The pin's names (pinNorms), and those of them that Gemini also
        -- confirmed for another place (Paris, Texas and Paris, France): an
        -- edit of this pin must leave the other one alone.
        function Whereabouts:splitNorms(D, pin)
            local own, shared = {}, {}
            for _i, norm in ipairs(self:pinNorms(D, pin)) do
                local list = bookdata.is_shared(D, norm, pin.place.key) and shared or own
                list[#list + 1] = norm
            end
            return own, shared
        end

        -- Moves the pin's mentions and names to the place new_key.
        function Whereabouts:repointPin(D, pin, new_key)
            local old_key = pin.place.key
            local own, shared = self:splitNorms(D, pin)
            if old_key ~= new_key then bookdata.clear_marks(D, old_key) end
            for _i, norm in ipairs(shared) do bookdata.redirect(D, norm, old_key, new_key) end
            bookdata.repoint(D, old_key, new_key, own)
            self:editDone(old_key, new_key, true)
        end

        -- An InputDialog titled `title` that searches the gazetteer and shows
        -- the ranked rows as a pick list. A choice runs
        -- self[method](self, arg, row, cleaned, norm), guarded.
        function Whereabouts:searchPlace(title, method, arg)
            ask(title, _("Search"), function(text)
                self:guarded("searchResults", text, method, arg)
            end)
        end

        function Whereabouts:searchResults(text, method, arg)
            if not self:getPack() then return end
            local cleaned = matcher.clean_selection(text)
            local norm = self.pack.fold.fold(cleaned)
            local rows = norm ~= "" and self:placesFor(norm) or {}
            if #rows == 0 then
                info(T(_("No place called “%1” in the map pack."), cleaned))
                return
            end
            local list = self:rankedRows(self:getBook(), rows, self:currentPos())
            self:showPickList(cleaned, list, function(row)
                self:guarded(method, arg, row, cleaned, norm)
            end)
        end

        -- Change place ---------------------------------------------------

        function Whereabouts:changePlace(pin)
            if not self:getPack() then return end
            local D = self:getBook()
            local key = pin.place.key
            -- Candidates for the names read so far; the change itself moves
            -- every name (pinNorms).
            local rows, seen = {}, {}
            for _i, norm in ipairs(self:readNorms(D, pin)) do
                for _j, r in ipairs(self:placesFor(norm)) do
                    local k = "g" .. r.id
                    if k ~= key and not seen[k] then
                        seen[k] = true
                        rows[#rows + 1] = r
                    end
                end
            end
            local list = self:rankedRows(D, rows, self:currentPos())
            self:showPickList(pin.label or pin.place.name, list, function(row)
                self:guarded("changePlaceTo", pin, row)
            end, {
                text = _("Search…"),
                callback = function()
                    self:searchPlace(_("Search for a place"), "changePlaceTo", pin)
                end,
            })
        end

        function Whereabouts:changePlaceTo(pin, row)
            local D = self:getBook()
            self:repointPin(D, pin, self:addPlace(D, row))
        end

        -- Mark as fictional -----------------------------------------------

        function Whereabouts:markFictional(pin)
            if not self:getPack() then return end
            local label = pin.label or pin.place.name
            self:searchPlace(T(_("Place “%1” near…"), label), "placeNear", pin)
        end

        -- A fictional place named after the pin, a little east of anchor
        -- (see bookdata.beside).
        function Whereabouts:placeNear(pin, anchor)
            local D = self:getBook()
            local lat, lon = bookdata.beside(D, anchor)
            local new_key = bookdata.add_custom_place(D, {
                name = pin.label or pin.place.name,
                lat = lat, lon = lon,
                fictional = true, anchor = anchor.name,
                country = anchor.country, country_name = anchor.country_name,
                admin1 = anchor.admin1, kind = "fictional",
            })
            self:repointPin(D, pin, new_key)
        end

        -- Remove ------------------------------------------------------------

        function Whereabouts:removePinPlace(pin)
            if not self:getPack() then return end
            local D = self:getBook()
            local key = pin.place.key
            local norms, shared = self:splitNorms(D, pin)
            bookdata.clear_marks(D, key)
            for _i, norm in ipairs(norms) do bookdata.remove_name(D, norm) end
            for _i, norm in ipairs(shared) do bookdata.redirect(D, norm, key, nil) end
            self:editDone(key, nil, false)
        end

        -- Add a place -------------------------------------------------------

        -- The reading position, or nil after telling the reader (both Add
        -- flows record a mention there).
        function Whereabouts:knownPos()
            local pos, pos_known = self:currentPos()
            if pos_known then return pos end
            info(_("Whereabouts works with EPUB books."))
            return nil
        end

        function Whereabouts:addSearchedPlace(_unused, row, cleaned, norm)
            local pos = self:knownPos()
            if not pos then return end
            self:placeChosen(self:getBook(), row, cleaned, norm, pos, nil, true, "manual")
        end

        function Whereabouts:addPlaceAt(lon, lat)
            if not self:knownPos() then return end
            if not self:getPack() then return end
            ask(_("Name this place"), _("Add Here"), function(name)
                self:guarded("addNamedPlace", name, lon, lat)
            end, { text = _("Search…"), on_ok = function(name)
                self:guarded("searchResults", name, "addSearchedPlace")
            end })
        end

        function Whereabouts:addNamedPlace(name, lon, lat)
            local pos = self:knownPos()
            if not pos then return end
            local D = self:getBook()
            local norm = self.pack.fold.fold(name)
            local key = bookdata.add_custom_place(D, { name = name, lat = lat, lon = lon, kind = "custom" })
            if norm ~= "" then
                bookdata.confirm_name(D, norm, key) -- a later scan maps the name here
                self:addMention(D, { key = key, text = name, norm = norm,
                    ch = pos.ch, off = pos.off, source = "manual" })
            end
            self:editDone(nil, key, false)
        end
    end,
}
