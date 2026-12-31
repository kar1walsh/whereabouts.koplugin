-- The book's own map (a mixin on Whereabouts): the kind of book, choosing a
-- picture from the book as its map, reading the names written on it (one Gemini
-- request, only when the reader asks), and the tile source the map then uses.
-- Device-only (KOReader UI modules); the flow spec runs it under stand-ins.
local ButtonDialog = require("ui/widget/buttondialog")
local InputDialog = require("ui/widget/inputdialog")
local ConfirmBox = require("ui/widget/confirmbox")
local InfoMessage = require("ui/widget/infomessage")
local UIManager = require("ui/uimanager")
local logger = require("logger")
local T = require("ffi/util").template
local _ = require("gettext")
local N_ = _.ngettext
local bookdata = require("whereabouts/bookdata")
local bookmap = require("whereabouts/bookmap")
local bookpics = require("whereabouts/bookpics")
local maplabels = require("whereabouts/maplabels")
local ui_poster = require("whereabouts/ui_poster")
local viewmodel = require("whereabouts/viewmodel")

local function info(text)
    UIManager:show(InfoMessage:new{ text = text })
end

local KINDS = {
    { id = "real", text = _("Real World") },
    { id = "real_invented", text = _("Real World With Fictional Places") },
    { id = "invented", text = _("Fictional World") },
}

-- Pictures smaller than this on their longer side are not offered as the map.
local MIN_SIDE = 300

-- Gemini reads these; others (GIF) cannot be sent.
local MIME = { jpg = "image/jpeg", jpeg = "image/jpeg", png = "image/png", webp = "image/webp" }

return {
    install = function(Whereabouts)
        -- A file inside the book, or nil (not an EPUB, or no such file).
        function Whereabouts:bookFileContent(path)
            local doc = self.ui.document
            if not (doc and doc.getDocumentFileContent) then return nil end
            local ok, data = pcall(doc.getDocumentFileContent, doc, path)
            return ok and type(data) == "string" and data or nil
        end

        -- Menus ----------------------------------------------------------------

        function Whereabouts:kindMenu()
            local items = {}
            for i, k in ipairs(KINDS) do
                items[i] = {
                    text = k.text,
                    checked_func = function() return bookdata.kind(self:getBook()) == k.id end,
                    callback = function()
                        local D = self:getBook()
                        bookdata.set_kind(D, k.id, "reader")
                        self.book_dirty = true
                        self:saveBook()
                    end,
                }
            end
            return items
        end

        -- Book Type: a scan finds it out, and the reader can change it.
        function Whereabouts:genreMenu()
            local names = { history = _("History"), fiction = _("Fiction") }
            local items = {}
            for i, id in ipairs({ "history", "fiction" }) do
                items[i] = {
                    text = names[id],
                    radio = true,
                    checked_func = function() return bookdata.genre(self:getBook()) == id end,
                    callback = function()
                        local D = self:getBook()
                        bookdata.set_genre(D, id)
                        D.guard = nil -- Spoiler Guard follows the type again
                        self.book_dirty = true
                        self:saveBook()
                    end,
                }
            end
            return {
                text_func = function() return T(_("Book Type: %1"), names[bookdata.genre(self:getBook()) or ""] or _("Not Set")) end,
                help_text = _("History: real events, with biographies and travel. Spoiler Guard is off, and a place with an old name says what it is called today.\n\nFiction: novels and stories. Spoiler Guard is on.\n\nA scan sets this by itself. Your own choice stays."),
                sub_item_table = items,
            }
        end

        -- Book's Maps: the book's maps on one screen, and what can be done with them.
        function Whereabouts:bookMapsDialog()
            local D = self:getBook()
            local maps = bookdata.maps(D)
            local lines = {}
            if #maps == 0 then
                lines[1] = _("None chosen: the world map is used.")
            else
                lines[1] = T(N_("%1 map:", "%1 maps:", #maps), #maps)
                for i, m in ipairs(maps) do
                    local title = self:mapTitle(m, i)
                    lines[#lines + 1] = "• " .. (bookmap.first(D) == m.id and T(_("%1 (default)"), title) or title)
                end
            end
            local dialog
            local function go(method)
                return function()
                    UIManager:close(dialog)
                    self:guarded(method)
                end
            end
            local has = #maps > 0
            dialog = ButtonDialog:new{
                title = _("Book's Maps") .. "\n\n" .. table.concat(lines, "\n"),
                title_align = "left",
                buttons = {
                    { { text = _("Choose Maps from the Book…"), callback = go("chooseBookMap") } },
                    { { text = _("Rename a Map…"), enabled = has, callback = go("renameMapMenu") },
                      { text = _("Remove a Map…"), enabled = has, callback = go("removeMapMenu") } },
                    { { text = _("Use World Map Only"), enabled = has, callback = go("useWorldMap") } },
                    { { text = _("Close"), callback = function() UIManager:close(dialog) end } },
                },
            }
            UIManager:show(dialog)
        end

        -- A long press on a map: makes it the one this book opens on, or, when it is
        -- already, goes back to the map with most of the places. done(): afterwards.
        function Whereabouts:askDefaultMap(id, title, done)
            local D = self:getBook()
            local clear = bookmap.first(D) == id
            UIManager:show(ConfirmBox:new{
                text = clear and T(_("“%1” is this book's default map. Stop using it as the default?\n\nThe map with the most places then opens first."), title)
                    or T(_("Always open this book on “%1”?"), title),
                ok_text = clear and _("Remove Default") or _("Set as Default"),
                ok_callback = function()
                    D.first_map = not clear and id or nil
                    self.book_dirty = true
                    self:saveBook()
                    if done then done() end
                end,
            })
        end

        -- The map's tiles ------------------------------------------------------

        -- The tile source of the book's map, or nil (none chosen, or it cannot be
        -- read: then the reader is told once, and the world map is used).
        -- The map the open map screen shows, or the one the book would open on.
        function Whereabouts:mapInUse(D)
            local view = self.view
            if view and view.kind == "book" and view.map then return view.map end
            return self:pickMap(D, { at = self:at(), scope = "book", page = "" })
        end

        -- The map most of view's places are on (view: at, scope, page, map, key).
        -- A Show on Map target opens on the best map for it; otherwise the reader's
        -- choice of map to open first comes before any count.
        function Whereabouts:pickMap(D, view)
            local target = view.key and (D.places[view.key] or view.place)
            local home = target and bookmap.home(D, target)
            if home then return home end
            local first = bookmap.first(D)
            if first then return first end
            local at = viewmodel.on_map(view.at)
            local all = viewmodel.book_map(D, at)
            local set = all
            local scope = view.scope or "page"
            if scope ~= "book" then
                set = viewmodel.pins_of(all, viewmodel.chapter_mentions(D, at))
                if scope == "page" then
                    local page = viewmodel.pins_of(all, viewmodel.page_mentions(D, at, view.page or ""))
                    if #page > 0 then set = page end
                end
                if #set == 0 then set = all end
            end
            return bookmap.choose(D, set, view.map, bookdata.kind(D))
        end

        -- Up to three of the places map m draws, for its name: those whose best
        -- map it is first, then the rest, each most mentioned first.
        local function named_places(D, m)
            local times = {}
            for _i, mention in ipairs(D.mentions or {}) do
                times[mention.key] = (times[mention.key] or 0) + math.max(1, tonumber(mention.times) or 1)
            end
            local list = {}
            for key, p in pairs(D.places) do
                local s = bookdata.spot(D, p, m.id)
                if s and s.how == "drawn" and p.name then
                    list[#list + 1] = { name = viewmodel.capitalised(p.name), n = times[key] or 0,
                        own = bookmap.home(D, p) == m.id and 1 or 0 }
                end
            end
            table.sort(list, function(a, b)
                if a.own ~= b.own then return a.own > b.own end
                if a.n ~= b.n then return a.n > b.n end
                return a.name < b.name
            end)
            local names = {}
            for i = 1, math.min(3, #list) do names[i] = list[i].name end
            return names
        end

        -- The name the plugin gives map m, before any repeat is numbered: its
        -- printed title, its caption, the places it draws, or "Map N".
        -- A title printed all in capitals, "WILDERLAND", reads as "Wilderland".
        -- "HMS" stays as it is.
        local CAPS = { hms = true, uss = true, ss = true, usa = true, uk = true, ii = true, iii = true, iv = true }
        local function not_shouting(title)
            if title:find("%u") and not title:find("%l") then
                return (viewmodel.capitalised(title:lower()):gsub("%f[%w]%a+%f[%W]", function(word)
                    return CAPS[word:lower()] and word:upper() or nil
                end))
            end
            return title
        end

        local function own_name(self, D, m, i)
            if type(m.name) == "string" and m.name ~= "" then return m.name end
            local caption = bookpics.useful_title(m.title)
            if type(m.printed) == "string" and m.printed ~= "" then
                -- The caption has the same title with its capitals right.
                if caption and caption:upper() == m.printed:upper() then return not_shouting(caption) end
                return not_shouting(m.printed)
            end
            if caption then return not_shouting(caption) end
            local names = named_places(D, m)
            if #names == 3 then return T(_("Map of %1, %2 and %3"), names[1], names[2], names[3]) end
            if #names == 2 then return T(_("Map of %1 and %2"), names[1], names[2]) end
            if #names == 1 then return T(_("Map of %1"), names[1]) end
            return T(_("Map %1"), i)
        end

        -- Map m's name: the reader's own, else the one the plugin gives it; a
        -- name an earlier map already has gets "(2)", "(3)"...
        function Whereabouts:mapTitle(m)
            local D = self:getBook()
            local seen = {}
            for i, map in ipairs(bookdata.maps(D)) do
                local name = own_name(self, D, map, i)
                seen[name] = (seen[name] or 0) + 1
                if map.id == m.id then
                    return seen[name] > 1 and T(_("%1 (%2)"), name, seen[name]) or name
                end
            end
            return own_name(self, D, m, 1)
        end

        -- The Maps button: the world map and the book's maps, the shown one ticked.
        function Whereabouts:chooseShownMap()
            local view = self.view
            if not (view and view.kind == "book") then return end
            local D = self:getBook()
            local dialog
            local function row(id, title)
                local first = bookmap.first(D) == id
                return { {
                    text = (id == view.map and "✓ " or "") .. (first and T(_("%1 (default)"), title) or title),
                    align = "left",
                    callback = function()
                        UIManager:close(dialog)
                        if id ~= view.map then self:reopenMap(id) end
                    end,
                    hold_callback = function()
                        self:askDefaultMap(id, title, function()
                            UIManager:close(dialog)
                            self:guarded("chooseShownMap")
                        end)
                    end,
                } }
            end
            local buttons = { row(bookmap.WORLD, _("World Map")) }
            for i, m in ipairs(bookdata.maps(D)) do buttons[#buttons + 1] = row(m.id, self:mapTitle(m, i)) end
            dialog = ButtonDialog:new{ title = _("Maps") .. "\n" .. _("Hold a map to make it the default."), buttons = buttons }
            UIManager:show(dialog)
        end

        -- Opens the map again in the same view, on map_id (nil: the best one).
        function Whereabouts:reopenMap(map_id, target)
            local view = self.view
            local scope, empty = view and view.scope, view and view.empty
            if not target and view and view.key then
                target = { key = view.key, place = view.place, label = view.label, pos = view.pos, found = view.found }
            end
            if view and view.widget then UIManager:close(view.widget) end
            self.view = nil
            self:openMap(scope, target, map_id, empty)
        end

        -- The tile source of book map map_id (nil: the first), or nil when there is
        -- none or it cannot be read; then it is left out of the choice from now on
        -- and, unless quiet, the reader is told the world map is used.
        function Whereabouts:pictureSource(D, map_id, quiet)
            local m = map_id and bookdata.map(D, map_id) or not map_id and bookdata.maps(D)[1]
            if not m or bookmap.skip[m.id] then return nil end
            local held = self.picture
            if held and held.path == m.path and held.turn == m.turn then return held.source end
            self:dropPicture()
            local data = self:bookFileContent(m.path)
            local source, err
            if data then source, err = require("whereabouts/pictiles").new{ data = data, turn = m.turn } end
            if not source then
                logger.warn("Whereabouts: book map unreadable:", tostring(err or "missing"))
                bookmap.skip[m.id] = true
                if not quiet then info(_("The book's map could not be read. The world map is shown instead.")) end
                return nil
            end
            self.picture = { path = m.path, turn = m.turn, source = source }
            return source
        end

        function Whereabouts:dropPicture()
            local held = self.picture
            self.picture = nil
            if held and held.source and held ~= self.picture_kept then pcall(held.source.free, held.source) end
        end

        -- Choosing the map -----------------------------------------------------

        function Whereabouts:chooseBookMap()
            local pics = bookpics.list(function(path) return self:bookFileContent(path) end)
            if not pics[1] then
                info(_("This book has no pictures that could be its map."))
                return
            end
            self:showBookPicture(pics, 1)
        end

        -- Shows pics[i] (the next big enough one), then asks whether it is the map.
        function Whereabouts:showBookPicture(pics, i)
            local data, pic
            while i <= #pics do
                data = self:bookFileContent(pics[i].path)
                if bookpics.big_enough(data) then pic = pics[i] break end
                i = i + 1
            end
            if not pic then
                -- Maps added on the way: offer to read their names straight away.
                if pics.added then return self:mapsAdded(_("No more pictures in this book.")) end
                info(_("No more pictures in this book."))
                return
            end
            local ok, bb = pcall(function()
                return require("ui/renderimage"):renderImageData(data, #data)
            end)
            if not ok or not bb then
                return self:showBookPicture(pics, i + 1)
            end
            local w, h = bb:getWidth(), bb:getHeight()
            -- An ornament or a chapter mark: far too small to read as a map.
            if math.max(w, h) < MIN_SIDE then
                if bb.free then bb:free() end
                return self:showBookPicture(pics, i + 1)
            end
            local viewer = ui_poster.viewer{
                image = bb,
                with_title_bar = true,
                title_text = T(_("Picture %1 of %2"), i, #pics),
                caption = pic.alt,
            }
            -- Holding a picture (not dragging it) makes it the map the book opens on.
            local release = viewer.onHoldRelease
            function viewer.onHoldRelease(v, arg, ges)
                local x, y = v._pan_relative_x or 0, v._pan_relative_y or 0
                local still = v._panning and ges and ges.pos and math.abs(ges.pos.x - x) < (v.pan_threshold or 0)
                    and math.abs(ges.pos.y - y) < (v.pan_threshold or 0)
                if not still then return release(v, arg, ges) end
                v._panning = false
                self:guarded("holdBookPicture", { path = pic.path, w = w, h = h, title = pic.alt }, pics)
                return true
            end
            -- Closing the picture asks whether it is the map.
            function viewer.onClose(v)
                UIManager:close(v)
                local dialog
                local added = false
                for _i, m in ipairs(bookdata.maps(self:getBook())) do if m.path == pic.path then added = true end end
                dialog = ButtonDialog:new{
                    title = _("Is this one of the book's maps?"),
                    buttons = {
                        { { text = added and _("Already Added") or _("Add This Map"), enabled = not added, callback = function()
                            UIManager:close(dialog)
                            self:guarded("addBookMap", { path = pic.path, w = w, h = h, title = pic.alt }, pics, i)
                        end } },
                        { { text = _("Next Picture"), callback = function()
                            UIManager:close(dialog)
                            self:guarded("showBookPicture", pics, i + 1)
                        end } },
                        { { text = _("Done"), callback = function()
                            UIManager:close(dialog)
                            if pics.added then self:guarded("mapsAdded") end
                        end } },
                    },
                }
                UIManager:show(dialog)
                return true
            end
            UIManager:show(viewer)
        end

        -- A picture held in the chooser: the default map, added to the book's maps first.
        function Whereabouts:holdBookPicture(pic, pics)
            local D = self:getBook()
            local function find()
                for _i, m in ipairs(bookdata.maps(D)) do if m.path == pic.path then return m end end
            end
            local have = find()
            if have then return self:askDefaultMap(have.id, self:mapTitle(have)) end
            UIManager:show(ConfirmBox:new{
                text = _("Add this map and always open this book on it?"),
                ok_text = _("Set as Default"),
                ok_callback = function()
                    if not bookdata.add_map(D, pic) then
                        info(T(_("This book already has %1 maps. Remove one under This Book → Book's Maps first."), bookdata.MAX_MAPS))
                        return
                    end
                    D.first_map, pics.added = find().id, true
                    self.book_dirty = true
                    self:saveBook()
                end,
            })
        end

        -- Adds pic as one of the book's maps, then shows the next picture.
        function Whereabouts:addBookMap(pic, pics, i)
            local D = self:getBook()
            if not bookdata.add_map(D, pic) then
                info(T(_("This book already has %1 maps. Remove one under This Book → Book's Maps first."), bookdata.MAX_MAPS))
                return
            end
            pics.added = true
            self.book_dirty = true
            self:saveBook()
            self:showBookPicture(pics, i + 1)
        end

        function Whereabouts:renameMapMenu()
            local D = self:getBook()
            local dialog
            local buttons = {}
            for _i, m in ipairs(bookdata.maps(D)) do
                buttons[#buttons + 1] = { { text = self:mapTitle(m), align = "left", callback = function()
                    UIManager:close(dialog)
                    self:askMapName(m.id)
                end } }
            end
            dialog = ButtonDialog:new{ title = _("Rename a Map"), buttons = buttons }
            UIManager:show(dialog)
        end

        -- Saving an empty name goes back to the one the plugin gives the map.
        function Whereabouts:askMapName(id)
            local D = self:getBook()
            local m = bookdata.map(D, id)
            if not m then return end
            local dialog
            dialog = InputDialog:new{
                title = _("Map Name"),
                input = self:mapTitle(m),
                description = _("Leave it empty to use the name Whereabouts gives it."),
                buttons = { {
                    { text = _("Cancel"), id = "close", callback = function() UIManager:close(dialog) end },
                    { text = _("Save"), is_enter_default = true, callback = function()
                        local text = (dialog:getInputText() or ""):gsub("^%s+", ""):gsub("%s+$", "")
                        UIManager:close(dialog)
                        m.name = text ~= "" and text:sub(1, 80) or nil
                        self.book_dirty = true
                        self:saveBook()
                        self:refreshList()
                    end },
                } },
            }
            UIManager:show(dialog)
            dialog:onShowKeyboard()
        end

        function Whereabouts:removeMapMenu()
            local D = self:getBook()
            local dialog
            local buttons = {}
            for i, m in ipairs(bookdata.maps(D)) do
                buttons[#buttons + 1] = { { text = self:mapTitle(m, i), align = "left", callback = function()
                    UIManager:close(dialog)
                    self:guarded("removeBookMap", m.id)
                end } }
            end
            dialog = ButtonDialog:new{ title = _("Remove a Map"), buttons = buttons }
            UIManager:show(dialog)
        end

        function Whereabouts:removeBookMap(id)
            local D = self:getBook()
            bookdata.remove_map(D, id)
            bookmap.skip[id] = nil
            self:dropPicture()
            self.book_dirty = true
            self:saveBook()
            if self.view and self.view.kind == "book" and self.view.widget then self:reopenMap() end
        end

        function Whereabouts:dropMaps(D)
            local ids = {}
            for _i, m in ipairs(bookdata.maps(D)) do ids[#ids + 1] = m.id end
            for _i, id in ipairs(ids) do bookdata.remove_map(D, id) end
        end

        function Whereabouts:useWorldMap()
            local D = self:getBook()
            self:dropMaps(D)
            self:dropPicture()
            self.book_dirty = true
            self:saveBook()
            if self.view and self.view.kind == "book" and self.view.widget then self:reopenMap() else self:refreshView(true) end
            info(_("The world map is used again."))
        end

        -- After a scan finds the book is set in a fictional world: offers its map, once.
        -- before: what to say first (the scan's result), or nil.
        -- A real-world book with fictional places: only when a picture is clearly a map.
        function Whereabouts:offerBookMap(D, before)
            local kind = bookdata.kind(D)
            if kind == "real" or bookmap.active(D) or D.book_map_offered then return false end
            local pics = bookpics.list(function(path) return self:bookFileContent(path) end)
            local ask
            if kind == "invented" then
                if not pics[1] then return false end
                ask = _("This book is set in a fictional world. Choose its map now?")
            else
                local made_up = false
                for _k, p in pairs(D.places) do if p.fictional then made_up = true end end
                if not (made_up and pics[1] and pics[1].score >= 3) then return false end
                ask = _("This book has a map. Use it for the book's fictional places?")
            end
            D.book_map_offered = true
            self.book_dirty = true
            UIManager:show(ConfirmBox:new{
                text = (before and before .. "\n\n" or "") .. ask,
                ok_text = _("Choose"),
                ok_callback = function() self:guarded("chooseBookMap") end,
            })
            return true
        end

        -- Reading the names on the map ----------------------------------------

        -- The ids of the book's maps Gemini can read, and of those on which the
        -- places found are not pinned yet.
        function Whereabouts:mapsToPin(D)
            local all, unread = {}, {}
            for _i, m in ipairs(bookdata.maps(D)) do
                if MIME[(m.path:match("%.(%w+)$") or ""):lower()] then
                    all[#all + 1] = m.id
                    if not m.read then unread[#unread + 1] = m.id end
                end
            end
            return all, unread
        end

        -- The reader has added maps: pins the places on them, or says when that
        -- happens. before: what to say first, or nil.
        function Whereabouts:mapsAdded(before)
            local function info(text) UIManager:show(InfoMessage:new{ text = (before and before .. "\n\n" or "") .. text }) end
            local D = self:getBook()
            local _all, unread = self:mapsToPin(D)
            if not unread[1] then
                if bookdata.maps(D)[1] and not _all[1] then
                    info(_("Gemini can't read this kind of picture. Choose another under This Book → Book's Maps."))
                elseif before then
                    UIManager:show(InfoMessage:new{ text = before })
                end
            elseif self.ai and self.ai.scope ~= "offline" then
                info(_("Map added. The places are pinned on it when the scan has finished."))
            elseif self.ai or not next(D.places) then
                info(_("Map added. Choose Scan Book for Places: its scan also pins the places on the book's maps."))
            elseif self:geminiKey() == "" then
                info(_("Map added. Pinning the places on it needs a Gemini API key. Add one under Settings, then choose Scan Book for Places."))
            else
                self:readMapLabels()
            end
        end

        function Whereabouts:readMapLabels()
            if self.ai then return self:scanRunning() end
            local ok, waits, connected = pcall(function()
                local manager = require("ui/network/manager")
                local linked = manager:isConnected()
                return manager:willRerunWhenOnline(function() self:guarded("readMapLabels") end), linked
            end)
            if ok and waits then
                if connected then
                    info(_("Wi-Fi is on, but there is no internet connection yet. Nothing was sent. Try again in a moment."))
                end
                return
            end
            self:pinPlaces()
        end

        -- The last step of a scan: pins the places found on the book's own maps.
        -- before(): the scan's result, said together with how this went; again: what
        -- the Scan Again button does when chapters were missed. False: nothing to pin.
        function Whereabouts:pinPlaces(before, again)
            local D = self:getBook()
            local _all, unread = self:mapsToPin(D)
            if not unread[1] or not next(D.places) then return false end
            local run = { D = D, scope = "labels", todo = unread, done = {}, sent = 0, unreadable = 0,
                n = { on_map = 0, near = 0 }, client = self:geminiClient(), before = before, retry = again }
            self.ai = run
            self:scanPhase(run, "pinning")
            self:aiLater(run, 0.1, "aiMapLabels")
            return true
        end

        -- One request per map, one after another.
        function Whereabouts:aiMapLabels(run)
            run.again = function() self:aiMapLabels(run) end
            if self:aiHeld(run) then return end
            self:scanPhase(run, "pinning")
            -- A map removed meanwhile is simply left out, and so is a damaged one:
            -- trying it again would not help.
            local m, data
            while run.todo[#run.done + 1] do
                m = bookdata.map(run.D, run.todo[#run.done + 1])
                data = m and self:bookFileContent(m.path)
                if data then break end
                if m then
                    m.read, run.unreadable, self.book_dirty = true, run.unreadable + 1, true
                end
                table.remove(run.todo, #run.done + 1)
            end
            if not data then return self:aiMapsDone(run) end
            local names, seen = {}, {}
            for _k, p in pairs(run.D.places) do
                if p.name and not seen[p.name] then
                    seen[p.name] = true
                    names[#names + 1] = p.name
                end
            end
            table.sort(names)
            local mime = MIME[(m.path:match("%.(%w+)$") or ""):lower()]
            local job, err = run.client:start(self:geminiKey(), self:checkModel(), maplabels.prompt(names), "low",
                { mime = mime, data = data })
            if not job then return self:aiStop(run, err, true) end
            run.sent = run.sent + 1
            self:aiAwait(run, job, "aiMapRead")
        end

        function Whereabouts:aiMapRead(run, result)
            if result.refused then
                -- Refused again next time, too: the map is left out, as a damaged one is.
                local m = bookdata.map(run.D, run.todo[#run.done + 1])
                if m then m.read, run.unreadable, self.book_dirty = true, run.unreadable + 1, true end
                table.remove(run.todo, #run.done + 1)
                return self:aiLater(run, 0.1, "aiMapLabels")
            end
            local labels = not result.partial and maplabels.parse(result.text)
            if not labels then
                return self:aiStop(run, _("Gemini's reading of the map could not be used."), true)
            end
            local P = self:getPack()
            if not P then return self:aiStop(run, nil) end
            local id = run.todo[#run.done + 1]
            local n = maplabels.apply(run.D, id, labels, P.fold.fold)
            local m = bookdata.map(run.D, id)
            if m then m.printed = labels.title end
            run.done[#run.done + 1] = id
            run.n.on_map, run.n.near = run.n.on_map + n.on_map, run.n.near + n.near
            run.last = n
            -- Kept map by map: a later map that fails does not lose this one.
            self.book_dirty = true
            self:saveBook()
            if run.todo[#run.done + 1] then return self:aiLater(run, 0.1, "aiMapLabels") end
            self:aiMapsDone(run)
        end

        -- Every map read (or removed meanwhile): says how it went.
        function Whereabouts:aiMapsDone(run)
            self.ai = nil
            self:closeProgress()
            self:saveBook()
            local pinned, total, lines = 0, 0, { run.before and run.before() }
            for _k, p in pairs(run.D.places) do
                total = total + 1
                for _i, id in ipairs(run.done) do
                    if bookdata.spot(run.D, p, id) then pinned = pinned + 1 break end
                end
            end
            if #run.done == 1 then
                lines[#lines + 1] = T(_("%1 of %2 places are pinned on the book's map."), pinned, total)
            elseif #run.done > 1 then
                lines[#lines + 1] = T(_("%1 of %2 places are pinned on the book's %3 maps."), pinned, total, #run.done)
            end
            if run.unreadable > 0 then
                lines[#lines + 1] = T(N_("%1 of the book's maps could not be read.", "%1 of the book's maps could not be read.", run.unreadable), run.unreadable)
            end
            self:refreshView(true)
            if not lines[1] then return info(_("No maps left to read.")) end
            self:scanDone(table.concat(lines, "\n\n"), run.retry)
        end
    end,
}
