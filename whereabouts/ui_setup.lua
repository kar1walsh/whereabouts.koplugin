-- The guided first setup, for a reader who has no Gemini key yet: the world map, the key,
-- then a first scan. Each step follows the one before, and Not Now ends it.
-- (A mixin on Whereabouts; device-only, the flow specs run it under stand-ins.)
local ConfirmBox = require("ui/widget/confirmbox")
local InfoMessage = require("ui/widget/infomessage")
local UIManager = require("ui/uimanager")
local T = require("ffi/util").template
local _ = require("gettext")

local bookdata = require("whereabouts/bookdata")

local STEPS = 3
local DONE = { _("World map"), _("Gemini key") }

-- step: its number; the ones before it are ticked.
local function ask(step, text, button, on_ok, on_cancel)
    local parts = { T(_("Set up Whereabouts: %1 of %2"), step, STEPS) }
    local ticks = {}
    for i = 1, step - 1 do ticks[i] = "\226\156\147 " .. DONE[i] end
    if ticks[1] then parts[2] = table.concat(ticks, "\n") end
    parts[#parts + 1] = text
    UIManager:show(ConfirmBox:new{
        text = table.concat(parts, "\n\n"),
        cancel_text = _("Not Now"),
        cancel_callback = on_cancel,
        ok_text = button,
        ok_callback = function() UIManager:nextTick(on_ok) end,
    })
end

return { install = function(Whereabouts)
    -- Whether the reader is still to be led: no key, and not put off.
    function Whereabouts:inSetup()
        return self:geminiKey() == "" and not self.settings:isTrue("setup_off")
    end

    -- Whether to ask, once for each book, if the open one is to be scanned.
    function Whereabouts:scanToOffer(D)
        return not (D.scan_offered or self.ai or not self.book_settings or not self:chapters():supported()
            or bookdata.ai_any(D) or next(D.scan.done))
    end

    function Whereabouts:noteScanOffered(D)
        D.scan_offered = true
        self.book_dirty = true
        self:saveBook()
    end

    -- size: of what is still to be downloaded, in MB. begun: some of it is here.
    function Whereabouts:setupMap(size, begun)
        local text = begun and _("First, the rest of the world map. It is %1 MB, over Wi-Fi, and stays on this device. You can keep reading.")
            or _("First, the world map. It is %1 MB, over Wi-Fi, and stays on this device. You can keep reading.")
        ask(1, T(text, size), _("Download"), function() self:mapStart(true) end)
    end

    -- After the map: the key, or with one typed in by now the scan.
    function Whereabouts:setupKey()
        if self:geminiKey() ~= "" then return self:setupScan() end
        ask(2, _("Next, your own Gemini key, from Google AI Studio. It finds the places in your books. You type it in once. It is kept on this device and sent only to Google."),
            _("Enter Key"),
            function() self:askGeminiKey(nil, function() self:guarded("setupScan") end) end,
            function()
                self.settings:saveSetting("setup_off", true)
                self.settings:flush()
                self:noteScanOffered(self:getBook())
            end)
    end

    function Whereabouts:setupScan()
        local D = self:getBook()
        if not self:scanToOffer(D) then
            return UIManager:show(InfoMessage:new{ text = _("Whereabouts is ready.") })
        end
        self:noteScanOffered(D)
        ask(3, _("Scan this book for places? Its text is sent to Google. It runs while you read."), _("Scan"),
            function() self:guarded("aiScan", "book") end)
    end
end }
