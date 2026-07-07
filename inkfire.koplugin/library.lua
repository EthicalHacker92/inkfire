--[[
InkFire — library.lua
Full-screen paged cover grid. Bookshelf-plugin ideas, our implementation:

  · hero card for the book you're in the middle of, grid below
  · swipe UP expands the grid (hero hides, more rows) — state remembered
  · status chips (Everything / Reading / Unread / Done) under the lane tabs
  · sort: Recent · Author · Series (series ordered by series_index)
  · optional title labels under covers, configurable columns (Settings)
  · HOLD a cover → the unified book modal (details / notes / tags)

Swipe west/east (or chevrons) to page; tap a cover to read.
Partial refresh per page turn — one flash only on entry.
Reads are read-only; per-book edits go through meta.lua's own store.
--]]

local Blitbuffer      = require("ffi/blitbuffer")
local CenterContainer = require("ui/widget/container/centercontainer")
local Device          = require("device")
local FrameContainer  = require("ui/widget/container/framecontainer")
local Geom            = require("ui/geometry")
local GestureRange    = require("ui/gesturerange")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan  = require("ui/widget/horizontalspan")
local IconButton      = require("ui/widget/iconbutton")
local IconWidget      = require("ui/widget/iconwidget")
local ImageWidget     = require("ui/widget/imagewidget")
local InputContainer  = require("ui/widget/container/inputcontainer")
local LeftContainer   = require("ui/widget/container/leftcontainer")
local OverlapGroup    = require("ui/widget/overlapgroup")
local ProgressWidget  = require("ui/widget/progresswidget")
local TextBoxWidget   = require("ui/widget/textboxwidget")
local TextWidget      = require("ui/widget/textwidget")
local UIManager       = require("ui/uimanager")
local VerticalGroup   = require("ui/widget/verticalgroup")
local VerticalSpan    = require("ui/widget/verticalspan")
local logger          = require("logger")
local _               = require("gettext")
local Screen          = Device.screen

local S    = require("plugins/inkfire.koplugin/style")
local Data = require("plugins/inkfire.koplugin/data")
local Meta = require("plugins/inkfire.koplugin/meta")

local LANES = {
    { key = "all",   label = _("All")   },
    { key = "books", label = _("Books") },
    { key = "manga", label = _("Manga") },
}

local STATUS_CHIPS = {
    { key = "any",     label = _("Everything") },
    { key = "reading", label = _("Reading")    },
    { key = "unread",  label = _("Unread")     },
    { key = "done",    label = _("Done")       },
}

local SORTS = {
    { key = "recent", label = _("Recent") },
    { key = "author", label = _("Author") },
    { key = "series", label = _("Series") },
}

local Library = InputContainer:extend{
    covers_fullscreen = true,
    on_open_file = nil,   -- function(filepath)
    lane   = "all",
    status = "any",
    page   = 1,
}

-- ── settings-backed knobs ─────────────────────────────────────────────────────

local function wantLabels()
    return G_reader_settings:nilOrTrue("inkfire_lib_labels")
end

local function gridCols()
    local v = tonumber(G_reader_settings:readSetting("inkfire_lib_cols"))
    if v and v >= 2 and v <= 5 then return math.floor(v) end
    return S.GRID_COLS
end

local function expanded()
    return G_reader_settings:isTrue("inkfire_lib_expanded")
end

local function setExpanded(on)
    G_reader_settings:saveSetting("inkfire_lib_expanded", on and true or false)
end

local function sortMode()
    return G_reader_settings:readSetting("inkfire_lib_sort") or "recent"
end

local function setSortMode(m)
    G_reader_settings:saveSetting("inkfire_lib_sort", m)
end

-- ── data shaping ──────────────────────────────────────────────────────────────

local function passesStatus(item, chip)
    if chip == "any" then return true end
    local st = Meta.effectiveStatus(item.file, item.status)
    if chip == "done"    then return st == "complete" end
    if chip == "reading" then return st ~= "complete" and item.pct > 0 end
    if chip == "unread"  then return st ~= "complete" and item.pct == 0 end
    return true
end

local function applySort(items, mode)
    if mode == "author" then
        table.sort(items, function(a, b)
            local aa = (a.authors or ""):lower()
            local bb = (b.authors or ""):lower()
            if aa ~= bb then return aa < bb end
            return a.title:lower() < b.title:lower()
        end)
    elseif mode == "series" then
        table.sort(items, function(a, b)
            local sa = (a.series or a.title):lower()
            local sb = (b.series or b.title):lower()
            if sa ~= sb then return sa < sb end
            local ia = tonumber(a.series_index) or 0
            local ib = tonumber(b.series_index) or 0
            if ia ~= ib then return ia < ib end
            return a.title:lower() < b.title:lower()
        end)
    end
    -- "recent" keeps Data.library()'s in-progress → new → finished order
    return items
end

function Library:reload()
    local ok, items = pcall(Data.library, self.lane)
    items = ok and items or {}
    local filtered = {}
    for _i, it in ipairs(items) do
        if passesStatus(it, self.status) then
            filtered[#filtered + 1] = it
        end
    end
    self._items = applySort(filtered, sortMode())
end

function Library:init()
    self.dimen = Geom:new{ w = Screen:getWidth(), h = Screen:getHeight() }
    self._items = {}
    local ok, err = pcall(function()
        self:reload()
        self:build()
    end)
    if not ok then
        logger.warn("InkFire Library build failed:", err)
    end
    self.ges_events = {
        SwipeNav = { GestureRange:new{ ges = "swipe", range = function() return self.dimen end } },
    }
end

function Library:perPage()
    return gridCols() * (self._rows or 2)
end

function Library:pageCount()
    return math.max(1, math.ceil(#self._items / self:perPage()))
end

-- tap + optional hold
local function tappable(widget, w, h, on_tap, on_hold)
    local t = InputContainer:new{ dimen = Geom:new{ w = w, h = h } }
    t[1] = widget
    t.ges_events = {
        Tap = { GestureRange:new{ ges = "tap", range = function() return t.dimen end } },
    }
    if on_hold then
        t.ges_events.Hold = { GestureRange:new{ ges = "hold", range = function() return t.dimen end } }
        t.onHold = function()
            on_hold()
            return true
        end
    end
    t.onTap = function()
        if on_tap then on_tap() end
        return true
    end
    return t
end

local function gridCover(item, w, h)
    local bb = Data.cover(item.file)
    local img
    if bb then
        img = FrameContainer:new{
            bordersize = S.BORDER_HAIR(), color = S.GRAY_FAINT,
            radius = S.RADIUS_SMALL(), padding = 0,
            ImageWidget:new{
                image = bb, image_disposable = false,
                width = w, height = h, scale_factor = 0,
            },
        }
    else
        img = FrameContainer:new{
            background = S.INK, radius = S.RADIUS_SMALL(),
            bordersize = 0, padding = S.SPACE_S(),
            width = w, height = h,
            CenterContainer:new{
                dimen = Geom:new{ w = w - 2 * S.SPACE_S(), h = h - 2 * S.SPACE_S() },
                TextBoxWidget:new{
                    text = item.title, face = S.fontCaption(),
                    fgcolor = S.PAPER, bgcolor = S.INK,
                    width = w - 2 * S.SPACE_S(), alignment = "center",
                },
            },
        }
    end
    -- Finished badge (respects the manual override from the book modal)
    if Meta.effectiveStatus(item.file, item.status) == "complete" then
        img = OverlapGroup:new{
            dimen = Geom:new{ w = w, h = h },
            img,
            FrameContainer:new{
                bordersize = 0, padding = S.SPACE_XS(), margin = 0,
                overlap_align = "right",
                IconWidget:new{ icon = S.ICON_CHECK,
                    width = S.dp(20), height = S.dp(20) },
            },
        }
    end
    return img
end

function Library:openModal(item)
    local BookModal = require("plugins/inkfire.koplugin/bookmodal")
    UIManager:show(BookModal:new{
        item = item,
        on_open_file = self.on_open_file,
        on_changed = function()
            self:reload()
            self:rebuild("partial")
        end,
    })
end

-- ── hero card (the book you're in the middle of) ──────────────────────────────

function Library:heroCard(inner_w)
    local ok, book = pcall(Data.continueBook)
    if not ok or not book then return nil end
    local cov_w = S.dp(96)
    local cov_h = math.floor(cov_w * 1.45)
    local pad   = S.SPACE_M()
    local text_w = inner_w - cov_w - 3 * pad

    local bb = Data.cover(book.file)
    local cover
    if bb then
        cover = FrameContainer:new{
            bordersize = 0, radius = S.RADIUS_SMALL(), padding = 0,
            ImageWidget:new{ image = bb, image_disposable = false,
                width = cov_w, height = cov_h, scale_factor = 0 },
        }
    else
        cover = FrameContainer:new{
            background = S.PAPER, radius = S.RADIUS_SMALL(),
            bordersize = 0, padding = 0, width = cov_w, height = cov_h,
            HorizontalSpan:new{ width = cov_w },
        }
    end

    local pct = book.pct or 0
    local bar = ProgressWidget:new{
        width = text_w, height = S.dp(8),
        percentage = pct,
        margin_v = 0, margin_h = 0, radius = S.dp(4), bordersize = 0,
    }
    local info = VerticalGroup:new{
        align = "left",
        TextBoxWidget:new{ text = book.title, face = S.fontTitle(), width = text_w },
        VerticalSpan:new{ width = S.SPACE_XS() },
        TextBoxWidget:new{ text = book.authors or "", face = S.fontCaption(),
            fgcolor = S.GRAY_MUTED, width = text_w },
        VerticalSpan:new{ width = S.SPACE_S() },
        bar,
        VerticalSpan:new{ width = S.SPACE_XS() },
        TextWidget:new{
            text = ("%d%%"):format(math.floor(pct * 100))
                .. (book.time_left and ("  ·  " .. book.time_left) or ""),
            face = S.fontCaption(), fgcolor = S.GRAY_MUTED,
        },
    }
    local card = FrameContainer:new{
        background = S.GRAY_CARD, radius = S.RADIUS_CARD(),
        bordersize = 0, padding = pad, width = inner_w,
        HorizontalGroup:new{
            align = "center",
            cover,
            HorizontalSpan:new{ width = pad },
            info,
        },
    }
    local file = book.file
    local item_for_modal = {
        file = file, title = book.title, authors = book.authors or "",
        pct = pct, status = book.status or "reading",
        is_manga = Data.isManga(file),
        series = book.series, series_index = book.series_index,
    }
    return tappable(card, inner_w, card:getSize().h,
        function() if self.on_open_file then self.on_open_file(file) end end,
        function() self:openModal(item_for_modal) end)
end

-- ── build ─────────────────────────────────────────────────────────────────────

function Library:build()
    local gut   = S.GUTTER()
    local w     = self.dimen.w
    local inner = w - 2 * gut

    local root = VerticalGroup:new{ align = "left" }
    local function add(x) root[#root + 1] = x end
    local function gap(px) add(VerticalSpan:new{ width = px }) end

    -- ── Header: lane tabs + sort + close ──
    local tabs = HorizontalGroup:new{}
    for i, lane in ipairs(LANES) do
        local active = lane.key == self.lane
        local label = TextWidget:new{
            text = lane.label,
            face = S.fontBody(),
            bold = active,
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
        local lane_key = lane.key
        tabs[#tabs + 1] = tappable(cell, label:getSize().w + S.SPACE_S(), cell:getSize().h,
            function() self:setLane(lane_key) end)
        if i < #LANES then tabs[#tabs + 1] = HorizontalSpan:new{ width = S.SPACE_L() } end
    end

    local sort_label = "↕ "
    for _i, s in ipairs(SORTS) do
        if s.key == sortMode() then sort_label = sort_label .. s.label end
    end
    local sort_txt = TextWidget:new{
        text = sort_label, face = S.fontCaption(), fgcolor = S.GRAY_MUTED,
    }
    local sort_btn = tappable(sort_txt, sort_txt:getSize().w + S.SPACE_M(),
        sort_txt:getSize().h + S.SPACE_S(), function() self:pickSort() end)

    local close_btn = IconButton:new{
        icon = S.ICON_CLOSE, width = S.ICON_SIZE(), height = S.ICON_SIZE(),
        padding = S.SPACE_S(),
        callback = function() self:close() end,
    }
    local right = HorizontalGroup:new{
        sort_btn,
        HorizontalSpan:new{ width = S.SPACE_M() },
        close_btn,
    }
    add(OverlapGroup:new{
        dimen = Geom:new{ w = inner, h = math.max(tabs:getSize().h, right:getSize().h) },
        LeftContainer:new{
            dimen = Geom:new{ w = inner, h = tabs:getSize().h },
            tabs,
        },
        FrameContainer:new{
            bordersize = 0, padding = 0, margin = 0,
            overlap_align = "right",
            right,
        },
    })
    gap(S.SPACE_S())

    -- ── Status chips ──
    local chips = HorizontalGroup:new{}
    for i, chip in ipairs(STATUS_CHIPS) do
        local active = chip.key == self.status
        local txt = TextWidget:new{
            text = chip.label, face = S.fontCaption(),
            fgcolor = active and S.PAPER or S.GRAY_MUTED,
        }
        local f = FrameContainer:new{
            background = active and S.INK or S.GRAY_CARD,
            bordersize = 0, radius = S.RADIUS_CARD(),
            padding = S.SPACE_XS(), padding_left = S.SPACE_M(), padding_right = S.SPACE_M(),
            txt,
        }
        local key = chip.key
        chips[#chips + 1] = tappable(f, f:getSize().w, f:getSize().h,
            function() self:setStatus(key) end)
        if i < #STATUS_CHIPS then chips[#chips + 1] = HorizontalSpan:new{ width = S.SPACE_S() } end
    end
    add(chips)
    gap(S.SPACE_M())

    -- ── Hero (hidden when the grid is expanded) ──
    local is_expanded = expanded()
    if not is_expanded then
        local hero = self:heroCard(inner)
        if hero then
            add(hero)
            gap(S.SPACE_M())
        end
    end

    -- ── Grid (row count adapts to what actually fits the screen) ──
    local cols   = gridCols()
    local gap_x  = S.SPACE_M()
    local cell_w = math.floor((inner - gap_x * (cols - 1)) / cols)
    local cov_h  = math.floor(cell_w * 1.45)
    local labels = wantLabels()
    local label_h = labels and S.dp(36) or 0
    local label_gap = labels and S.SPACE_XS() or 0
    local cell_h = cov_h + label_gap + label_h

    -- Header (and hero) already measured in root; reserve footer + breathing room.
    local chrome_h = root:getSize().h + S.dp(70) + 2 * gut
    local rows = math.max(1, math.floor(
        (self.dimen.h - chrome_h) / (cell_h + S.SPACE_M())))
    self._rows = rows
    if self.page > self:pageCount() then self.page = self:pageCount() end

    local start = (self.page - 1) * self:perPage()
    local grid = VerticalGroup:new{ align = "left" }
    local empty_lane = #self._items == 0

    if empty_lane then
        local msg
        if self.status ~= "any" then
            msg = _("Nothing matches this filter. Tap Everything to clear it.")
        elseif self.lane == "manga" then
            msg = _("No manga yet. Drop .cbz files via Transfer and they land here.")
        else
            msg = _("Nothing here yet. Send books over with Transfer.")
        end
        grid[1] = FrameContainer:new{
            background = S.GRAY_CARD, radius = S.RADIUS_CARD(),
            bordersize = 0, padding = S.SPACE_L(), width = inner,
            TextBoxWidget:new{ text = msg, face = S.fontBody(),
                width = inner - 2 * S.SPACE_L() },
        }
    else
        for r = 1, rows do
            local rowg = HorizontalGroup:new{ align = "top" }
            for c = 1, cols do
                local idx = start + (r - 1) * cols + c
                local item = self._items[idx]
                if item then
                    local cell = VerticalGroup:new{ align = "left" }
                    cell[#cell + 1] = gridCover(item, cell_w, cov_h)
                    if labels then
                        cell[#cell + 1] = VerticalSpan:new{ width = label_gap }
                        cell[#cell + 1] = TextBoxWidget:new{
                            text = item.title, face = S.fontCaption(),
                            fgcolor = S.GRAY_MUTED, width = cell_w,
                            height_max = label_h, height_overflow_show_ellipsis = true,
                        }
                    end
                    local item_ref = item
                    rowg[#rowg + 1] = tappable(cell, cell_w, cell_h,
                        function()
                            if self.on_open_file then self.on_open_file(item_ref.file) end
                        end,
                        function() self:openModal(item_ref) end)
                else
                    rowg[#rowg + 1] = HorizontalSpan:new{ width = cell_w }
                end
                if c < cols then rowg[#rowg + 1] = HorizontalSpan:new{ width = gap_x } end
            end
            grid[#grid + 1] = rowg
            if r < rows then grid[#grid + 1] = VerticalSpan:new{ width = S.SPACE_M() } end
        end
    end
    add(grid)

    -- ── Footer: pager + expand hint ──
    local footer = HorizontalGroup:new{
        IconButton:new{
            icon = S.ICON_CHEV_L, width = S.ICON_SIZE(), height = S.ICON_SIZE(),
            padding = S.SPACE_M(), enabled = self.page > 1,
            callback = function() self:turnPage(-1) end,
        },
        HorizontalSpan:new{ width = S.SPACE_M() },
        TextWidget:new{
            text = empty_lane and "" or
                ("%d / %d"):format(self.page, self:pageCount()),
            face = S.fontCaption(), fgcolor = S.GRAY_MUTED,
        },
        HorizontalSpan:new{ width = S.SPACE_M() },
        IconButton:new{
            icon = S.ICON_CHEV_R, width = S.ICON_SIZE(), height = S.ICON_SIZE(),
            padding = S.SPACE_M(), enabled = self.page < self:pageCount(),
            callback = function() self:turnPage(1) end,
        },
        HorizontalSpan:new{ width = S.SPACE_L() },
        TextWidget:new{
            text = is_expanded and _("swipe ↓ hero") or _("swipe ↑ expand"),
            face = S.fontCaption(), fgcolor = S.GRAY_FAINT,
        },
    }
    local used = root:getSize().h
    local remaining = self.dimen.h - used - footer:getSize().h - 2 * gut
    gap(math.max(S.SPACE_S(), remaining))
    add(CenterContainer:new{
        dimen = Geom:new{ w = inner, h = footer:getSize().h },
        footer,
    })

    self[1] = FrameContainer:new{
        background = S.PAPER,
        bordersize = 0, margin = 0, padding = gut,
        width = self.dimen.w, height = self.dimen.h,
        root,
    }
end

function Library:rebuild(refreshtype)
    local ok, err = pcall(function() self:build() end)
    if not ok then logger.warn("InkFire Library rebuild failed:", err); return end
    UIManager:setDirty(self, refreshtype or "partial")
end

function Library:setLane(lane)
    if lane == self.lane then return end
    self.lane = lane
    self.page = 1
    self:reload()
    self:rebuild("partial")
end

function Library:setStatus(status)
    if status == self.status then return end
    self.status = status
    self.page = 1
    self:reload()
    self:rebuild("partial")
end

function Library:pickSort()
    local ButtonDialogTitle = require("ui/widget/buttondialogtitle")
    local dialog
    local buttons = {}
    for _i, s in ipairs(SORTS) do
        local key, label = s.key, s.label
        buttons[#buttons + 1] = {{
            text = (key == sortMode()) and ("✓ " .. label) or label,
            callback = function()
                UIManager:close(dialog)
                if key ~= sortMode() then
                    setSortMode(key)
                    self.page = 1
                    self:reload()
                    self:rebuild("partial")
                end
            end,
        }}
    end
    dialog = ButtonDialogTitle:new{ title = _("Sort library"), buttons = buttons }
    UIManager:show(dialog)
end

function Library:turnPage(dir)
    local target = self.page + dir
    if target < 1 or target > self:pageCount() then return end
    self.page = target
    self:rebuild("partial")
end

function Library:onSwipeNav(_, ges)
    if ges.direction == "west" then
        self:turnPage(1)
    elseif ges.direction == "east" then
        self:turnPage(-1)
    elseif ges.direction == "north" then
        -- expand: hide the hero, more rows for the grid (remembered)
        if not expanded() then
            setExpanded(true)
            self.page = 1
            self:rebuild("partial")
        end
    elseif ges.direction == "south" then
        -- collapse back to the hero first; a second swipe closes
        if expanded() then
            setExpanded(false)
            self.page = 1
            self:rebuild("partial")
        else
            self:close()
        end
    end
    return true
end

function Library:onShow()
    UIManager:setDirty(self, function() return "flashui", self.dimen end)
    return true
end

function Library:close()
    UIManager:close(self, "flashpartial")
end

return Library
