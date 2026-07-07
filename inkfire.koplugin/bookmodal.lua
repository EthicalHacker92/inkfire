--[[
InkFire — bookmodal.lua
The unified book modal (Bookshelf-plugin idea, our implementation):
hold a cover anywhere → one dialog with tabs instead of scattered screens.

  Details · Notes · Tags

Reads are read-only everywhere (bookinfo cache, .sdr sidecars). The only
writes go through meta.lua (our own store): tags and status overrides.
E-ink discipline: opens with flashui, tab switches are partial repaints.
--]]

local Blitbuffer      = require("ffi/blitbuffer")
local CenterContainer = require("ui/widget/container/centercontainer")
local Device          = require("device")
local DocSettings     = require("docsettings")
local FrameContainer  = require("ui/widget/container/framecontainer")
local Geom            = require("ui/geometry")
local GestureRange    = require("ui/gesturerange")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan  = require("ui/widget/horizontalspan")
local IconButton      = require("ui/widget/iconbutton")
local ImageWidget     = require("ui/widget/imagewidget")
local InputContainer  = require("ui/widget/container/inputcontainer")
local InputDialog     = require("ui/widget/inputdialog")
local ScrollableContainer = require("ui/widget/container/scrollablecontainer")
local TextBoxWidget   = require("ui/widget/textboxwidget")
local TextWidget      = require("ui/widget/textwidget")
local UIManager       = require("ui/uimanager")
local VerticalGroup   = require("ui/widget/verticalgroup")
local VerticalSpan    = require("ui/widget/verticalspan")
local logger          = require("logger")
local _               = require("gettext")
local T               = require("ffi/util").template
local Screen          = Device.screen

local S    = require("plugins/inkfire.koplugin/style")
local Data = require("plugins/inkfire.koplugin/data")
local Meta = require("plugins/inkfire.koplugin/meta")

local TABS = {
    { key = "details", label = _("Details") },
    { key = "notes",   label = _("Notes")   },
    { key = "tags",    label = _("Tags")    },
}

local BookModal = InputContainer:extend{
    covers_fullscreen = true,
    item = nil,          -- library item: file/title/authors/pct/status/series…
    tab  = "details",
    on_open_file = nil,  -- function(file)
    on_changed   = nil,  -- called after tag/status writes so the grid can refresh
}

local function tappable(widget, w, h, on_tap)
    local t = InputContainer:new{ dimen = Geom:new{ w = w, h = h } }
    t[1] = widget
    t.ges_events = {
        Tap = { GestureRange:new{ ges = "tap", range = function() return t.dimen end } },
    }
    t.onTap = function()
        if on_tap then on_tap() end
        return true
    end
    return t
end

function BookModal:init()
    self.dimen = Geom:new{ w = Screen:getWidth(), h = Screen:getHeight() }
    self.ges_events = {
        SwipeDismiss = { GestureRange:new{ ges = "swipe", range = function() return self.dimen end } },
    }
    local ok, err = pcall(function() self:build() end)
    if not ok then logger.warn("InkFire BookModal build failed:", err) end
end

-- ── Sidecar annotations, read-only (new + legacy formats) ─────────────────────

local function readAnnotations(file)
    local out = {}
    local ok = pcall(function()
        if not DocSettings:hasSidecarFile(file) then return end
        local ds = DocSettings:open(file)
        -- modern format
        local ann = ds:readSetting("annotations")
        if type(ann) == "table" then
            for _, a in ipairs(ann) do
                if a.text and a.text ~= "" then
                    out[#out + 1] = { text = a.text, note = a.note, page = a.pageno or a.page }
                end
            end
        end
        -- legacy highlight format
        if #out == 0 then
            local hl = ds:readSetting("highlight")
            if type(hl) == "table" then
                for page, list in pairs(hl) do
                    if type(list) == "table" then
                        for _, h in ipairs(list) do
                            if h.text and h.text ~= "" then
                                out[#out + 1] = { text = h.text, note = h.note, page = page }
                            end
                        end
                    end
                end
            end
        end
    end)
    if not ok then return {} end
    table.sort(out, function(a, b) return (tonumber(a.page) or 0) < (tonumber(b.page) or 0) end)
    return out
end

-- ── Tab bodies ────────────────────────────────────────────────────────────────

function BookModal:detailsBody(inner_w)
    local it = self.item
    local g = VerticalGroup:new{ align = "left" }
    local function row(k, v)
        if not v or v == "" then return end
        g[#g + 1] = HorizontalGroup:new{
            TextWidget:new{ text = k, face = S.fontCaption(), fgcolor = S.GRAY_MUTED },
            HorizontalSpan:new{ width = S.SPACE_S() },
            TextBoxWidget:new{ text = tostring(v), face = S.fontBody(),
                width = inner_w - S.dp(110) },
        }
        g[#g + 1] = VerticalSpan:new{ width = S.SPACE_S() }
    end
    local status = Meta.effectiveStatus(it.file, it.status)
    local status_label = status == "complete" and _("Finished")
        or (it.pct > 0 and T(_("Reading · %1%"), math.floor(it.pct * 100)) or _("Unread"))
    if Meta.statusOverride(it.file) then
        status_label = status_label .. _(" (set by you)")
    end
    row(_("Status"),  status_label)
    row(_("Author"),  it.authors)
    if it.series then
        row(_("Series"), it.series_index
            and T("%1 · #%2", it.series, it.series_index) or it.series)
    end
    row(_("Kind"), it.is_manga and _("Manga") or _("Book"))
    local fname = it.file:match("([^/]+)$") or it.file
    row(_("File"), fname)

    g[#g + 1] = VerticalSpan:new{ width = S.SPACE_M() }

    -- Action buttons: Open · Mark finished/unread (our store only)
    local overridden = Meta.statusOverride(it.file)
    local mark_label
    if status == "complete" then
        mark_label = _("Mark as unread")
    else
        mark_label = _("Mark as finished")
    end
    local function pill(label, cb, primary)
        local txt = TextWidget:new{
            text = label, face = S.fontBody(), bold = primary,
            fgcolor = primary and S.PAPER or S.INK,
        }
        local f = FrameContainer:new{
            background = primary and S.INK or S.PAPER,
            bordersize = primary and 0 or S.BORDER_HAIR(),
            color = S.GRAY_FAINT,
            radius = S.RADIUS_CARD(), padding = S.SPACE_M(),
            txt,
        }
        return tappable(f, f:getSize().w, f:getSize().h, cb)
    end
    local actions = HorizontalGroup:new{
        pill(_("Open"), function()
            local file = it.file
            self:close()
            if self.on_open_file then self.on_open_file(file) end
        end, true),
        HorizontalSpan:new{ width = S.SPACE_M() },
        pill(mark_label, function()
            if status == "complete" then
                -- unread: override only if the sidecar itself says complete
                Meta.setStatusOverride(it.file, it.status == "complete" and "reading" or nil)
            else
                Meta.setStatusOverride(it.file, "complete")
            end
            if self.on_changed then self.on_changed() end
            self:rebuild()
        end, false),
    }
    if overridden then
        actions[#actions + 1] = HorizontalSpan:new{ width = S.SPACE_M() }
        actions[#actions + 1] = pill(_("Trust KOReader"), function()
            Meta.setStatusOverride(it.file, nil)
            if self.on_changed then self.on_changed() end
            self:rebuild()
        end, false)
    end
    g[#g + 1] = actions
    return g
end

function BookModal:notesBody(inner_w)
    local notes = readAnnotations(self.item.file)
    local g = VerticalGroup:new{ align = "left" }
    if #notes == 0 then
        g[1] = TextBoxWidget:new{
            text = _("No highlights or notes in this book yet. Long-press text while reading to make some."),
            face = S.fontBody(), fgcolor = S.GRAY_MUTED, width = inner_w,
        }
        return g
    end
    for i, n in ipairs(notes) do
        if i > 60 then
            g[#g + 1] = TextWidget:new{
                text = T(_("… and %1 more"), #notes - 60),
                face = S.fontCaption(), fgcolor = S.GRAY_MUTED,
            }
            break
        end
        g[#g + 1] = FrameContainer:new{
            background = S.GRAY_CARD, radius = S.RADIUS_SMALL(),
            bordersize = 0, padding = S.SPACE_M(), width = inner_w,
            VerticalGroup:new{
                align = "left",
                TextBoxWidget:new{ text = "“" .. n.text .. "”",
                    face = S.fontBody(), width = inner_w - 2 * S.SPACE_M() },
                n.note and n.note ~= "" and VerticalSpan:new{ width = S.SPACE_XS() } or nil,
                n.note and n.note ~= "" and TextBoxWidget:new{
                    text = "— " .. n.note, face = S.fontCaption(),
                    fgcolor = S.GRAY_MUTED, width = inner_w - 2 * S.SPACE_M() } or nil,
            },
        }
        g[#g + 1] = VerticalSpan:new{ width = S.SPACE_S() }
    end
    return g
end

function BookModal:tagsBody(inner_w)
    local tags = Meta.tags(self.item.file)
    local g = VerticalGroup:new{ align = "left" }
    g[#g + 1] = TextBoxWidget:new{
        text = _("Tags live in InkFire's own store — your book files and KOReader data are never modified. Tap a tag to remove it."),
        face = S.fontCaption(), fgcolor = S.GRAY_MUTED, width = inner_w,
    }
    g[#g + 1] = VerticalSpan:new{ width = S.SPACE_M() }

    local rowg = HorizontalGroup:new{}
    local row_w = 0
    local function flushRow()
        if #rowg > 0 then
            g[#g + 1] = rowg
            g[#g + 1] = VerticalSpan:new{ width = S.SPACE_S() }
            rowg = HorizontalGroup:new{}
            row_w = 0
        end
    end
    local function chip(label, cb, primary)
        local txt = TextWidget:new{
            text = label, face = S.fontCaption(),
            fgcolor = primary and S.PAPER or S.INK,
        }
        local f = FrameContainer:new{
            background = primary and S.INK or S.GRAY_CARD,
            bordersize = 0, radius = S.RADIUS_CARD(),
            padding = S.SPACE_S(), padding_left = S.SPACE_M(), padding_right = S.SPACE_M(),
            txt,
        }
        local tp = tappable(f, f:getSize().w, f:getSize().h, cb)
        local cw = f:getSize().w + S.SPACE_S()
        if row_w + cw > inner_w then flushRow() end
        rowg[#rowg + 1] = tp
        rowg[#rowg + 1] = HorizontalSpan:new{ width = S.SPACE_S() }
        row_w = row_w + cw
    end

    for _i, t in ipairs(tags) do
        local tag = t
        chip("✕ " .. tag, function()
            Meta.removeTag(self.item.file, tag)
            if self.on_changed then self.on_changed() end
            self:rebuild()
        end, false)
    end
    chip(_("+ Add tag"), function() self:promptTag() end, true)
    flushRow()
    return g
end

function BookModal:promptTag()
    local dialog
    dialog = InputDialog:new{
        title = _("Add a tag"),
        input = "",
        buttons = {{
            { text = _("Cancel"), callback = function() UIManager:close(dialog) end },
            {
                text = _("Add"), is_enter_default = true,
                callback = function()
                    local v = dialog:getInputText()
                    UIManager:close(dialog)
                    if Meta.addTag(self.item.file, v) then
                        if self.on_changed then self.on_changed() end
                        self:rebuild()
                    end
                end,
            },
        }},
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

-- ── Frame ─────────────────────────────────────────────────────────────────────

function BookModal:build()
    local gut     = S.GUTTER()
    local w       = self.dimen.w
    local inner   = w - 2 * gut
    local it      = self.item

    local root = VerticalGroup:new{ align = "left" }
    local function add(x) root[#root + 1] = x end
    local function gap(px) add(VerticalSpan:new{ width = px }) end

    -- header: small cover + title/author + close
    local cov_w = S.dp(72)
    local cov_h = math.floor(cov_w * 1.45)
    local bb = Data.cover(it.file)
    local cover
    if bb then
        cover = FrameContainer:new{
            bordersize = S.BORDER_HAIR(), color = S.GRAY_FAINT,
            radius = S.RADIUS_SMALL(), padding = 0,
            ImageWidget:new{ image = bb, image_disposable = false,
                width = cov_w, height = cov_h, scale_factor = 0 },
        }
    else
        cover = FrameContainer:new{
            background = S.INK, radius = S.RADIUS_SMALL(),
            bordersize = 0, padding = 0, width = cov_w, height = cov_h,
            HorizontalSpan:new{ width = cov_w },
        }
    end
    local head_text_w = inner - cov_w - S.SPACE_M() - S.ICON_SIZE() - S.SPACE_M()
    local head = HorizontalGroup:new{
        align = "top",
        cover,
        HorizontalSpan:new{ width = S.SPACE_M() },
        VerticalGroup:new{
            align = "left",
            TextBoxWidget:new{ text = it.title, face = S.fontTitle(), width = head_text_w },
            VerticalSpan:new{ width = S.SPACE_XS() },
            TextBoxWidget:new{ text = it.authors or "", face = S.fontCaption(),
                fgcolor = S.GRAY_MUTED, width = head_text_w },
        },
        HorizontalSpan:new{ width = S.SPACE_M() },
        IconButton:new{
            icon = S.ICON_CLOSE, width = S.ICON_SIZE(), height = S.ICON_SIZE(),
            padding = S.SPACE_S(),
            callback = function() self:close() end,
        },
    }
    add(head)
    gap(S.SPACE_L())

    -- tab row
    local tabs = HorizontalGroup:new{}
    for i, tb in ipairs(TABS) do
        local active = tb.key == self.tab
        local label = TextWidget:new{
            text = tb.label, face = S.fontBody(), bold = active,
            fgcolor = active and S.INK or S.GRAY_MUTED,
        }
        local cell = VerticalGroup:new{
            align = "left",
            label,
            VerticalSpan:new{ width = S.SPACE_XS() },
            FrameContainer:new{
                background = active and S.INK or S.PAPER,
                bordersize = 0, padding = 0, margin = 0,
                width = label:getSize().w, height = S.dp(3),
                HorizontalSpan:new{ width = label:getSize().w },
            },
        }
        local key = tb.key
        tabs[#tabs + 1] = tappable(cell, label:getSize().w + S.SPACE_S(), cell:getSize().h,
            function() self:setTab(key) end)
        if i < #TABS then tabs[#tabs + 1] = HorizontalSpan:new{ width = S.SPACE_L() } end
    end
    add(tabs)
    gap(S.SPACE_M())

    -- body (scrollable)
    local body
    if self.tab == "notes" then
        body = self:notesBody(inner)
    elseif self.tab == "tags" then
        body = self:tagsBody(inner)
    else
        body = self:detailsBody(inner)
    end
    local body_h = self.dimen.h - root:getSize().h - 2 * gut
    add(ScrollableContainer:new{
        dimen = Geom:new{ w = inner, h = math.max(S.dp(80), body_h) },
        show_parent = self,
        body,
    })

    self[1] = FrameContainer:new{
        background = S.PAPER,
        bordersize = 0, margin = 0, padding = gut,
        width = self.dimen.w, height = self.dimen.h,
        root,
    }
end

function BookModal:rebuild()
    local ok, err = pcall(function() self:build() end)
    if not ok then logger.warn("InkFire BookModal rebuild failed:", err); return end
    UIManager:setDirty(self, "partial")
end

function BookModal:setTab(key)
    if key == self.tab then return end
    self.tab = key
    self:rebuild()
end

function BookModal:onSwipeDismiss(_, ges)
    if ges.direction == "south" then
        self:close()
    end
    return true
end

function BookModal:onShow()
    UIManager:setDirty(self, function() return "flashui", self.dimen end)
    return true
end

function BookModal:close()
    UIManager:close(self, "flashpartial")
end

return BookModal
