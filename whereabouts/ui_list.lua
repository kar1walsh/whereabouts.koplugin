-- The list of the book's places (a mixin on Whereabouts). It shows what the book
-- map shows, with the same spoiler guard, for the page, the chapter or the book.
-- Device-only (KOReader UI modules); the flow spec runs it under stand-ins.

local UIManager = require("ui/uimanager")
local T = require("ffi/util").template
local _ = require("gettext")

local bookdata = require("whereabouts/bookdata")
local listing = require("whereabouts/listing")
local viewmodel = require("whereabouts/viewmodel")
local bookmap = require("whereabouts/bookmap")

local HEADINGS = {
    towns = _("Cities and Towns"),
    areas = _("Countries and Regions"),
    nature = _("Rivers, Seas and Nature"),
    others = _("Other Places"),
    on_other_maps = _("On Other Maps"),
    not_on_map = _("Not on the Map"),
}

local SCOPES = {
    { id = "page", text = _("This Page"), none = _("No places on this page.") },
    { id = "chapter", text = _("This Chapter"), none = _("No places in this chapter so far.") },
    { id = "book", text = _("This Book"), none = "" },
}

return {
    install = function(Whereabouts)
        -- The rows of the scope chosen (self.list_scope), and whether the book has any.
        function Whereabouts:listRows()
            local D = self:getBook()
            local view = self.view and self.view.kind == "book" and self.view
            local at, text = view and view.at or self:at(), view and view.page
            local C = self:chapters()
            if not text and C:supported() then
                local ok, page = pcall(C.page_text, C, true)
                text = ok and type(page) == "string" and page or nil
            end
            at = viewmodel.with_page_names(D, at, text)
            local pins = self:addSymbols(D, viewmodel.book_map(D, at))
            local page = viewmodel.page_mentions(D, at, text or "")
            local shown = viewmodel.counted(D, at, pins, page, self.list_scope or "book")
            -- Places the map in use cannot show go last, under their own headings:
            -- those another map shows, then those no map shows. One the reader hid from the
            -- map stays where it is, and says so.
            local map_id = self:mapInUse(D)
            local placed, other, off = {}, {}, {}
            for _i, pin in ipairs(shown) do
                pin.hidden = bookdata.is_hidden(D, pin.place.key) or nil
                local list = bookmap.position(D, pin.place, map_id) and placed
                    or bookmap.home(D, D.places[pin.place.key] or pin.place) and other or off
                list[#list + 1] = pin
            end
            local rows = listing.rows(placed, self.pack.fold.fold, self:listByKind())
            for _i, part in ipairs({ { "on_other_maps", other }, { "not_on_map", off } }) do
                if part[2][1] then
                    rows[#rows + 1] = { group = part[1] }
                    local order = self:listByKind() == "story" and "story" or false
                    for _j, row in ipairs(listing.rows(part[2], self.pack.fold.fold, order)) do
                        if not row.group then rows[#rows + 1] = row end
                    end
                end
            end
            return rows, #pins > 0
        end

        -- The filter over the list, and what to say when nothing is left.
        -- nil for a document without chapters (a PDF): its page is not known.
        function Whereabouts:listScopes()
            if not self:chapters():supported() then return nil end
            local out, none = {}, ""
            for i, s in ipairs(SCOPES) do
                local current = s.id == (self.list_scope or "book")
                if current then none = s.none end
                out[i] = { text = s.text, current = current, callback = function() self:guarded("setListScope", s.id) end }
            end
            return out, none
        end

        function Whereabouts:listByKind()
            local order = self.settings:readSetting("list_by_kind")
            return (order == true or order == "story") and order or false
        end

        function Whereabouts:openList()
            if not self:getPack() then return end
            -- What the map under it shows: the page, the chapter or the book.
            local view = self.view and self.view.kind == "book" and self.view
            self.list_scope = view and self:chapters():supported() and view.scope or "book"
            local rows, any = self:listRows()
            if not any then
                -- Says why there is nothing yet.
                if not self.view then self:openMap() end
                return
            end
            local PlaceList = require("whereabouts/placelist")
            local props = self.ui.doc_props or {}
            local title = props.display_title or props.title or ""
            local scopes, none = self:listScopes()
            local list
            list = PlaceList:new{
                title = title ~= "" and T(_("Places in %1"), title) or _("Places"),
                rows = rows,
                scopes = scopes,
                none = none,
                by_kind = self:listByKind(),
                page = self.list_scope == "book" and self.list_page or 1,
                heading = function(group) return HEADINGS[group] end,
                where = function(pin) return self:listWhere(pin) end,
                on_tap = function(pin) self:guarded("showFromList", pin) end,
                on_hold = function(pin) self:guarded("showPlaceCard", pin) end,
                on_kind = function(by_kind) self:guarded("setListKind", by_kind) end,
                on_page = function(page) if self.list_scope == "book" then self.list_page = page end end,
                on_close = function() if self.list == list then self.list = nil end end,
            }
            self.list = list
            UIManager:show(list)
        end

        -- The small print of a row: where the place is.
        function Whereabouts:listWhere(pin)
            if pin.symbol == "country" and not pin.place.fictional then return _("Country") end
            local where, note = self:whereText(pin)
            if where == "" then return note or "" end
            return where
        end

        function Whereabouts:setListKind(by_kind)
            self.settings:saveSetting("list_by_kind", by_kind)
            self.settings:flush()
            self.list_page = 1
            if self.list then self.list:update{ rows = self:listRows(), by_kind = by_kind, page = 1 } end
        end

        function Whereabouts:setListScope(scope)
            self.list_scope = scope
            if not self.list then return end
            local rows = self:listRows()
            local scopes, none = self:listScopes()
            self.list:update{ rows = rows, scopes = scopes, none = none, page = scope == "book" and self.list_page or 1 }
        end

        -- After an edit made from the list.
        function Whereabouts:refreshList()
            if not self.list then return end
            local rows, any = self:listRows()
            if any then self.list:update{ rows = rows } else UIManager:close(self.list) end
        end

        -- The map on the place tapped, showing what the list did: the page, the chapter or the book.
        function Whereabouts:showFromList(pin)
            local D = self:getBook()
            local shown = bookmap.pins(D, { pin }, self:mapInUse(D))[1]
            if not shown or bookdata.is_hidden(D, pin.place.key) then return self:showPlaceCard(pin) end -- not on this map
            local scope = self.list_scope or "book"
            if self.list then UIManager:close(self.list) end
            if self.view and self.view.kind == "book" then
                self.view.scope = scope
                self:refreshView()
            else
                self:openMap(scope)
            end
            if self.view and self.view.widget then self.view.widget:goTo(shown.place, pin.symbol) end
        end
    end,
}
