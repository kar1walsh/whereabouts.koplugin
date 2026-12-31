-- List of Mentions, from the place card: every time the place's names come up in
-- the book (up to the page being read, with the spoiler guard on), with chapter,
-- page and the words around it. A tap goes to that page. (A mixin on Whereabouts;
-- device-only, the flow spec runs it under stand-ins, the rows are in mentions.lua.)
local InfoMessage = require("ui/widget/infomessage")
local UIManager = require("ui/uimanager")
local logger = require("logger")
local T = require("ffi/util").template
local _ = require("gettext")
local N_ = _.ngettext

local bookdata = require("whereabouts/bookdata")
local mentions = require("whereabouts/mentions")

local function info(text) UIManager:show(InfoMessage:new{ text = text }) end

-- Most hits searched for per name.
local MAX_HITS = 2000

return {
    install = function(Whereabouts)
        -- Whether this book can be searched for mentions (EPUB and the like, not PDF).
        function Whereabouts:canListMentions()
            local doc = self.ui and self.ui.document
            return self.ui and self.ui.rolling and doc ~= nil and type(doc.findAllText) == "function" or false
        end

        -- The names the book uses for the place of pin, as written there.
        function Whereabouts:namesOf(pin)
            local D, key = self:getBook(), pin.place.key
            local list = { pin.label, pin.place.name }
            for _i, m in ipairs(D.mentions) do
                if m.key == key and m.text then list[#list + 1] = m.text end
            end
            for norm in pairs(D.edits.chosen) do
                if bookdata.choice(D, norm) == key then
                    for _i, m in ipairs(D.mentions) do
                        if m.norm == norm and m.text then list[#list + 1] = m.text end
                    end
                end
            end
            return mentions.names(list)
        end

        -- The rows of the list for pin (see mentions.rows).
        function Whereabouts:mentionRows(pin)
            local doc = self.ui.document
            local hits = {}
            for _i, name in ipairs(self:namesOf(pin)) do
                local ok, found = pcall(doc.findAllText, doc, name, false, mentions.CONTEXT_WORDS, MAX_HITS, false)
                if ok and type(found) == "table" then
                    for _j, hit in ipairs(found) do hits[#hits + 1] = hit end
                elseif not ok then
                    logger.warn("Whereabouts: search for mentions failed:", found)
                end
            end
            local C = self:chapters()
            local last_page
            if self:guardOn() then
                local ok, page = pcall(doc.getCurrentPage, doc)
                last_page = ok and page or nil
            end
            return mentions.rows(hits, {
                page_of = function(xp)
                    local ok, page = pcall(doc.getPageFromXPointer, doc, xp)
                    return ok and page or nil
                end,
                chapter_of = function(xp)
                    local ok, name = pcall(function() return self:chapterName(C:chapter_of(xp)) end)
                    return ok and (name:gsub("^\226\128\156(.*)\226\128\157$", "%1")) or ""
                end,
                compare = function(a, b)
                    local ok, r = pcall(doc.compareXPointers, doc, a, b)
                    return ok and r or nil
                end,
                last_page = last_page,
            })
        end

        -- Finding the mentions takes a moment in a long book: a note says so first.
        function Whereabouts:showMentions(pin)
            if not self:canListMentions() then
                return info(_("Mentions can only be listed in books with text, such as EPUB."))
            end
            local note = InfoMessage:new{ text = _("Finding mentions…") }
            UIManager:show(note)
            UIManager:forceRePaint()
            UIManager:nextTick(function()
                local ok, rows = pcall(self.mentionRows, self, pin)
                UIManager:close(note)
                if not ok then
                    logger.warn("Whereabouts: mentions failed:", rows)
                    return info(_("Whereabouts hit an error. Details are in crash.log."))
                end
                self:showMentionList(pin, rows)
            end)
        end

        function Whereabouts:showMentionList(pin, rows)
            local name = pin.label or pin.place.name
            if #rows == 0 then
                local text = self:guardOn() and T(_("“%1” does not come up in the text up to this page."), name)
                    or T(_("“%1” does not come up in the text as it is written on the map."), name)
                return info(text)
            end
            local Menu = require("ui/widget/menu")
            local TextBoxWidget = require("ui/widget/textboxwidget")
            local items = {}
            for i, row in ipairs(rows) do
                local quote = table.concat({
                    TextBoxWidget.PTF_HEADER,
                    row.chapter ~= "" and row.chapter .. "\n" or "",
                    row.before ~= "" and "…" .. row.before .. " " or "",
                    TextBoxWidget.PTF_BOLD_START, row.name, TextBoxWidget.PTF_BOLD_END,
                    row.after ~= "" and (row.after:find("^[%p]") and "" or " ") .. row.after .. "…" or "",
                })
                items[i] = { text = quote, mandatory = row.page and T(_("p. %1"), row.page) or "", row = row }
            end
            local menu
            menu = Menu:new{
                title = T(N_("%1: %2 Mention", "%1: %2 Mentions", #rows), name, #rows),
                item_table = items,
                items_per_page = 6,
                items_max_lines = 4,
                multilines_forced = true,
                covers_fullscreen = true,
                is_borderless = true,
                is_popout = false,
                onMenuChoice = function(_menu, item)
                    UIManager:close(menu)
                    self:goToMention(item.row)
                end,
                close_callback = function() UIManager:close(menu) end,
            }
            UIManager:show(menu)
        end

        -- Closes the map and goes to the mention; Back comes back to where the reader was.
        function Whereabouts:goToMention(row)
            if self.view and self.view.widget then UIManager:close(self.view.widget) end
            self.view = nil
            if self.list then UIManager:close(self.list) end
            self.ui.link:addCurrentLocationToStack()
            self.ui.rolling:onGotoXPointer(row.start, row.start)
        end
    end,
}
