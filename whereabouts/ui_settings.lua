-- The Settings submenu: the Gemini key and model (a mixin on Whereabouts).
-- Device-only (KOReader UI modules); the flow spec runs it under stand-ins.

local InfoMessage = require("ui/widget/infomessage")
local InputDialog = require("ui/widget/inputdialog")
local UIManager = require("ui/uimanager")
local T = require("ffi/util").template
local _ = require("gettext")

-- The final check is one request a book and decides what stays on the map: a
-- stronger model does it. The chapters need a fast one.
local MODELS = { model = "gemini-3.5-flash-lite", check = "gemini-3.8-flash" }

return {
    install = function(Whereabouts)
        -- Gemini: the reader's own key, typed in here and used by nothing
        -- else. Another plugin's key is never looked for.
        function Whereabouts:geminiKey()
            local key = self.settings:readSetting("gemini_key")
            return type(key) == "string" and key or ""
        end

        -- what: "model" (the chapters, the default) or "check" (the final check).
        function Whereabouts:geminiModel(what)
            return MODELS[what or "model"]
        end

        function Whereabouts:checkModel() return self:geminiModel("check") end

        -- What My Atlas shows. How it looks as a sleep screen is under Map Sleep Screen.
        function Whereabouts:atlasMenu()
            return {
                {
                    text = _("Places to Show"),
                    help_text = _("The kinds of places My Atlas shows. The others are kept, and come back when you tick them again."),
                    sub_item_table_func = function()
                        local items = {}
                        for i, v in ipairs({ { "town", _("Towns") }, { "city", _("Cities") }, { "capital", _("Capitals") }, { "country", _("Countries") } }) do
                            items[i] = {
                                text = v[2],
                                checked_func = function() return self:atlasShows(v[1]) end,
                                callback = function()
                                    local hidden = self.settings:readSetting("atlas_hidden") or {}
                                    hidden[v[1]] = not hidden[v[1]] or nil
                                    self.settings:saveSetting("atlas_hidden", hidden)
                                    self.settings:flush()
                                end,
                            }
                        end
                        return items
                    end,
                },
                {
                    text = _("Finished Books Only"),
                    help_text = _("My Atlas leaves out the books you are still reading. A book counts as finished when you reach its last chapter, or mark it as finished in KOReader."),
                    checked_func = function() return self:atlasFinished() end,
                    callback = function()
                        self.settings:saveSetting("atlas_finished", not self:atlasFinished())
                        self.settings:flush()
                    end,
                },
                {
                    text = _("Keep Deleted Books in My Atlas"),
                    help_text = _("My Atlas is made of the books on this device. With this on, it also shows books you deleted and books that are only on your other devices."),
                    checked_func = function() return self:atlasAll() end,
                    callback = function()
                        self.settings:saveSetting("atlas_all", not self:atlasAll())
                        self.settings:flush()
                    end,
                },
            }
        end

        -- The sub_item_table of the Settings menu entry.
        function Whereabouts:settingsMenu()
            local items = {
                {
                    text_func = function()
                        local key = self:geminiKey()
                        if key == "" then return _("Gemini API Key: Not Set") end
                        return T(_("Gemini API Key: Set (…%1)"), key:sub(-4))
                    end,
                    keep_menu_open = true,
                    callback = function(touchmenu) self:askGeminiKey(touchmenu) end,
                },
                {
                    text_func = function()
                        local names = { page = _("Page"), chapter = _("Chapter"), book = _("Book") }
                        return T(_("Map Opens On: %1"), names[self:openOn() or ""] or _("Default"))
                    end,
                    help_text = _("The view the map opens on. Default: the page being read, or its chapter or the whole book when there is nothing to show. Page, Chapter or Book: always that view. Page, Chapter and Book on the map still switch between them."),
                    sub_item_table_func = function()
                        local items = {}
                        for _i, v in ipairs({ { "default", _("Default") }, { "page", _("Page") }, { "chapter", _("Chapter") }, { "book", _("Book") } }) do
                            items[#items + 1] = {
                                text = v[2],
                                radio = true,
                                checked_func = function() return (self:openOn() or "default") == v[1] end,
                                callback = function()
                                    self.settings:saveSetting("open_on", v[1])
                                    self.settings:flush()
                                end,
                            }
                        end
                        return items
                    end,
                },
                -- Where the device draws its own sleep screen, only the map at the end of a book.
                self:sleepScreenHere() and { text = _("Map Sleep Screen"), sub_item_table_func = function() return self:sleepMenu() end }
                    or self:endMapItem(),
                { text = _("Atlas Settings"), sub_item_table_func = function() return self:atlasMenu() end },
                -- The switches, the shortest name first.
                {
                    text = _("Map Scale"),
                    help_text = _("Kilometres and miles in the corner of the world map. A book's own maps have none."),
                    checked_func = function() return self:mapScale() end,
                    callback = function()
                        self.settings:saveSetting("map_scale", not self:mapScale())
                        self.settings:flush()
                        local view = self.view
                        if view and view.widget then view.widget:update{ scale = self:mapScale() } end
                    end,
                },
                {
                    text = _("Fade Map Switch"),
                    help_text = _("Shows a switch on the real-world map that turns it grey, so that the book's places stand out. Not on a book's own maps."),
                    checked_func = function() return self:fadeSwitch() end,
                    callback = function()
                        local show = not self:fadeSwitch()
                        self.settings:saveSetting("fade_switch", show)
                        -- Without the switch no map is faded, and with it back none is at first.
                        self.settings:saveSetting("fade_map", false)
                        self.settings:flush()
                        local view = self.view
                        if view and view.widget then view.widget:update{ fade_switch = show, fade_map = false } end
                    end,
                },
                {
                    text = _("Page View Places"),
                    help_text = _("When a page names more than one place, Page view opens on the first, with a card at the bottom of the map to go from one to the next. Turned off, it opens where most of the places are, and the target button shows them all."),
                    checked_func = function() return self:pageCard() end,
                    callback = function()
                        self.settings:saveSetting("page_card", not self:pageCard())
                        self.settings:flush()
                        self:refreshView()
                    end,
                },
                {
                    text = _("Bold Place Names"),
                    checked_func = function() return self.settings:isTrue("bold_names") end,
                    callback = function()
                        self.settings:saveSetting("bold_names", not self.settings:isTrue("bold_names"))
                        self.settings:flush()
                        local view = self.view
                        if view and view.widget then view.widget:update{ bold_labels = self.settings:isTrue("bold_names") } end
                    end,
                },
                {
                    text = _("Last Place Mentioned"),
                    help_text = _("On a page or chapter that names no places, the map shows the last place mentioned before it, even in an earlier chapter, and says so for a moment."),
                    checked_func = function() return self:lastMentioned() end,
                    callback = function()
                        self.settings:saveSetting("last_mentioned", not self:lastMentioned())
                        self.settings:flush()
                        self:refreshView()
                    end,
                },
            }
            if require("whereabouts/ui_sync").URL then
                table.insert(items, 2, { text = _("Coordinates (Sync Devices)"), sub_item_table_func = function() return self:syncMenu() end })
            end
            -- Only while there is a map to get: otherwise its version is under About.
            if self.map_run or not self:mapVersion() or self:mapOutdated() then
                table.insert(items, 1, {
                    text_func = function() return self:mapMenuText() end,
                    callback = function() self:mapMenuTap() end,
                })
            end
            return items
        end

        -- The saved key is never put in the dialog. after: called when a key was saved.
        function Whereabouts:askGeminiKey(touchmenu, after)
            local dialog
            local function save(value)
                UIManager:close(dialog)
                self.settings:saveSetting("gemini_key", value)
                self.settings:flush()
                if touchmenu and touchmenu.updateItems then touchmenu:updateItems() end
            end
            dialog = InputDialog:new{
                title = _("Gemini API Key"),
                description = _("Your own key from Google AI Studio. Kept on this device, sent only to Google."),
                input = "",
                text_type = "password",
                buttons = { {
                    {
                        text = _("Cancel"),
                        id = "close",
                        callback = function() UIManager:close(dialog) end,
                    },
                    {
                        text = _("Remove Key"),
                        callback = function() save("") end,
                    },
                    {
                        text = _("Save"),
                        is_enter_default = true,
                        callback = function()
                            local text = (dialog:getInputText() or ""):gsub("%s+", "")
                            if text == "" then return end -- nothing typed: the saved key stays
                            if #text < 20 or text:find("[^%w%-%._]") then
                                UIManager:show(InfoMessage:new{ text = _("That does not look like a Gemini API key. Nothing was saved.") })
                                return
                            end
                            save(text)
                            if after then after() end
                        end,
                    },
                } },
            }
            UIManager:show(dialog)
            dialog:onShowKeyboard()
        end

    end,
}
