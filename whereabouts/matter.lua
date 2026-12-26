-- The parts of a book that are not its story or argument: title pages, notes,
-- an index. Pure Lua 5.1.
local matter = {}

local TITLES = {}
for _, t in ipairs({ "cover", "title page", "half title", "half title page", "copyright", "copyright page", "contents", "table of contents",
    "dedication", "dedication page", "acknowledgements", "acknowledgments", "notes", "endnotes", "footnotes", "notes and sources",
    "bibliography", "selected bibliography", "select bibliography", "references", "works cited", "index", "credits", "permissions",
    "illustration credits", "image credits", "photo credits", "about the author", "about the authors", "about the publisher", "also by the author",
    "other titles", "praise", "newsletter", "by the same author", "footnote", "sources", "selected sources", "note on sources",
    "further reading", "picture acknowledgements", "picture credits", "list of maps", "list of illustrations", "maps and illustrations",
    "the full project gutenberg license" }) do TITLES[t] = true end
local STARTS = { "also by ", "other books by ", "books by ", "works by ", "praise for ",
    "notes to book ", "notes to chapter ", "notes to part ", "notes to volume ", "notes to preface", "notes to the preface" }

-- No such part is this much of a book: its table of contents is badly made, and
-- "Cover" or "Contents" stands for the story too.
matter.MAX_SHARE = 0.35

-- The numbers of the chapters to pass over: { [ch] = true }. n: how many there
-- are, title(ch), pages: how many each has.
function matter.extras(n, title, pages)
    local total, out = 0, {}
    for i = 1, n do total = total + (pages[i] or 0) end
    for i = 1, n do
        out[i] = matter.is_extra(title(i)) and (pages[i] or 0) <= total * matter.MAX_SHARE or nil
    end
    return out
end

-- Whether a chapter called title (in English) is such a part. Only a plain
-- match counts: "Notes from the Coast" is a chapter like any other.
function matter.is_extra(title)
    local t = (title or ""):lower():gsub("\226\132\162", ""):gsub("[%s%p]+", " "):gsub("^ ", ""):gsub(" $", "")
    if TITLES[t] then return true end
    for _, s in ipairs(STARTS) do if t:sub(1, #s) == s then return true end end
    return false
end

return matter
