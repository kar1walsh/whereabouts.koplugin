-- Whereabouts where no book is open: KOReader's home screen. Device-only (KOReader UI
-- modules). There it is My Atlas and Sync All Books, in the menu and as gestures. It is an
-- object of its own: nothing that is for an open book runs there.
local DataStorage = require("datastorage")
local Dispatcher = require("dispatcher")
local InfoMessage = require("ui/widget/infomessage")
local LuaSettings = require("luasettings")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local _ = require("gettext")

local sync = require("whereabouts/ui_sync")
local syncall = require("whereabouts/ui_syncall")

local M = {}

local Home = WidgetContainer:extend{ name = "whereabouts", is_doc_only = false }

-- The gestures that work with a book open and without one. Their ids must never change.
function M.actions()
    Dispatcher:registerAction("whereabouts_atlas", {
        category = "none",
        event = "WhereaboutsAtlas",
        title = _("Whereabouts: My Atlas"),
        general = true,
    })
    if not sync.URL then return end
    Dispatcher:registerAction("whereabouts_sync_all", {
        category = "none",
        event = "WhereaboutsSyncAll",
        title = _("Whereabouts: Sync All Books"),
        general = true,
    })
end

function Home:init()
    self:onDispatcherRegisterActions()
    if self.ui.menu then self.ui.menu:registerToMainMenu(self) end
end

function Home:onDispatcherRegisterActions() M.actions() end

function Home:addToMainMenu(menu_items)
    menu_items.whereabouts = {
        text = _("Whereabouts"),
        sorting_hint = "tools",
        sub_item_table_func = function()
            return {
                {
                    text = _("My Atlas"),
                    keep_menu_open = true,
                    callback = function(touchmenu)
                        touchmenu:closeMenu()
                        self:onWhereaboutsAtlas()
                    end,
                },
                sync.URL and self:syncAllItem() or nil,
            }
        end,
    }
end

function Home:onWhereaboutsAtlas()
    self:guarded("openAtlas")
    return true
end

function Home:onNetworkConnected() syncall.resume() end

-- What of Whereabouts works without a book, and nothing else.
function M.install(Whereabouts)
    for _i, name in ipairs({ "guarded", "syncOn", "syncAll", "syncAllItem", "onWhereaboutsSyncAll" }) do
        Home[name] = Whereabouts[name]
    end

    -- The atlas is shown by a Whereabouts without a book, which is there as long as its map.
    function Home:openAtlas()
        if self.atlas and self.atlas.view then return end
        local wb = Whereabouts:extend{
            settings = LuaSettings:open(DataStorage:getSettingsDir() .. "/whereabouts.lua"),
            ui = {},
            -- The world map is not here: it is downloaded with a book open.
            mapMenuTap = function(_self, why)
                UIManager:show(InfoMessage:new{
                    text = why .. "\n\n" .. _("Open a book, then choose Whereabouts → Settings to download the map.") })
            end,
        }
        self.atlas = wb
        local function done()
            wb:closePack()
            if self.atlas == wb then self.atlas = nil end
        end
        local ok, err = pcall(wb.openCollection, wb)
        local widget = wb.view and wb.view.widget
        if not widget then done()
        else
            local closed = widget.on_close
            widget.on_close = function()
                closed()
                done()
            end
        end
        if not ok then error(err, 0) end
    end

    -- KOReader makes one of the plugin for the home screen and one for each open book.
    local new = Whereabouts.new
    function Whereabouts:new(o)
        if o and o.ui and not o.ui.document then return Home:new(o) end
        return new(self, o)
    end
end

return M
