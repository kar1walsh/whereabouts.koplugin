-- The Settings submenu: the Gemini key and model (a mixin on Whereabouts).
-- Device-only (KOReader UI modules); the flow spec runs it under stand-ins.

local InfoMessage = require("ui/widget/infomessage")
local InputDialog = require("ui/widget/inputdialog")
local UIManager = require("ui/uimanager")
local T = require("ffi/util").template
local _ = require("gettext")

-- The final check is one request a book and decides what stays on the map: a
-- stronger model does it. The chapters need a fast one.
local MODELS = {
    model = { setting = "gemini_model", default = "gemini-3.5-flash-lite", title = _("Model for Scanning") },
    check = { setting = "gemini_check_model", default = "gemini-3.8-flash", title = _("Model for Checking and Maps") },
}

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
            local m = MODELS[what or "model"]
            local model = self.settings:readSetting(m.setting)
            return type(model) == "string" and model ~= "" and model or m.default
        end

        function Whereabouts:checkModel() return self:geminiModel("check") end

        -- The sub_item_table of the Settings menu entry.
        function Whereabouts:settingsMenu()
            return {
                {
                    text_func = function()
                        local key = self:geminiKey()
                        if key == "" then return _("Gemini API Key: Not Set") end
                        return T(_("Gemini API Key: Set (…%1)"), key:sub(-4))
                    end,
                    keep_menu_open = true,
                    callback = function(touchmenu) self:askGemini("key", touchmenu) end,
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
                    text = _("Last Place Mentioned"),
                    help_text = _("On a page that names no places, the map shows the last place mentioned before it, and says so for a moment. Turned off, the map opens on the chapter there."),
                    checked_func = function() return self:lastMentioned() end,
                    callback = function()
                        self.settings:saveSetting("last_mentioned", not self:lastMentioned())
                        self.settings:flush()
                        self:refreshView()
                    end,
                },
                {
                    text = _("Scale"),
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
                    text_func = function() return self:mapMenuText() end,
                    callback = function() self:mapMenuTap() end,
                },
                {
                    text = _("Gemini Models"),
                    sub_item_table = {
                        {
                            text_func = function() return T(_("Scanning: %1"), self:geminiModel()) end,
                            keep_menu_open = true,
                            callback = function(touchmenu) self:askGemini("model", touchmenu) end,
                        },
                        {
                            text_func = function() return T(_("Checking and Maps: %1"), self:checkModel()) end,
                            keep_menu_open = true,
                            callback = function(touchmenu) self:askGemini("check", touchmenu) end,
                        },
                    },
                },
            }
        end

        -- what: "key", "model" or "check". The saved key is never put in the dialog.
        function Whereabouts:askGemini(what, touchmenu)
            local is_key = what == "key"
            local dialog
            local function save(value)
                UIManager:close(dialog)
                self.settings:saveSetting(is_key and "gemini_key" or MODELS[what].setting, value)
                self.settings:flush()
                if touchmenu and touchmenu.updateItems then touchmenu:updateItems() end
            end
            dialog = InputDialog:new{
                title = is_key and _("Gemini API Key") or MODELS[what].title,
                description = is_key
                    and _("Your own key from Google AI Studio. Kept on this device, sent only to Google.")
                    or T(_("Leave empty for %1."), MODELS[what].default),
                input = is_key and "" or self:geminiModel(what),
                text_type = is_key and "password" or nil,
                buttons = { {
                    {
                        text = _("Cancel"),
                        id = "close",
                        callback = function() UIManager:close(dialog) end,
                    },
                    {
                        text = is_key and _("Remove Key") or _("Default"),
                        callback = function() save("") end,
                    },
                    {
                        text = _("Save"),
                        is_enter_default = true,
                        callback = function()
                            local text = (dialog:getInputText() or ""):gsub("%s+", "")
                            if is_key then
                                if text == "" then return end -- nothing typed: the saved key stays
                                if #text < 20 or text:find("[^%w%-%._]") then
                                    UIManager:show(InfoMessage:new{ text = _("That does not look like a Gemini API key. Nothing was saved.") })
                                    return
                                end
                            else
                                text = text:gsub("^models/", "")
                                if text:find("[^%w%-%._]") then
                                    UIManager:show(InfoMessage:new{ text = _("That does not look like a model name. Nothing was saved.") })
                                    return
                                end
                            end
                            save(text)
                        end,
                    },
                } },
            }
            UIManager:show(dialog)
            dialog:onShowKeyboard()
        end

    end,
}
