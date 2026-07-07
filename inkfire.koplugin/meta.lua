--[[
InkFire — meta.lua
Per-book metadata that NEVER touches book files or KOReader's .sdr sidecars.
Tags and read-status overrides live in our own settings file
(inkfire_meta.lua in KOReader's settings dir), keyed by file path.

Bookshelf-plugin idea, our implementation: the book modal edits this store;
data display layers merge it read-only.
--]]

local DataStorage = require("datastorage")
local LuaSettings = require("luasettings")

local M = {}

local _store
local function store()
    if not _store then
        _store = LuaSettings:open(DataStorage:getSettingsDir() .. "/inkfire_meta.lua")
    end
    return _store
end

local function bookTable(file)
    local all = store():readSetting("books") or {}
    return all, all[file] or {}
end

local function saveBook(file, tbl)
    local all = store():readSetting("books") or {}
    -- drop empty records so the file stays tiny
    if (not tbl.tags or #tbl.tags == 0) and tbl.status_override == nil then
        all[file] = nil
    else
        all[file] = tbl
    end
    store():saveSetting("books", all)
    store():flush()
end

--- Tags for a file, always a (possibly empty) array of strings.
function M.tags(file)
    local _, b = bookTable(file)
    return b.tags or {}
end

function M.addTag(file, tag)
    tag = tag and tag:gsub("^%s+", ""):gsub("%s+$", "") or ""
    if tag == "" then return false end
    local _, b = bookTable(file)
    b.tags = b.tags or {}
    for _, t in ipairs(b.tags) do
        if t:lower() == tag:lower() then return false end
    end
    b.tags[#b.tags + 1] = tag
    saveBook(file, b)
    return true
end

function M.removeTag(file, tag)
    local _, b = bookTable(file)
    if not b.tags then return end
    for i, t in ipairs(b.tags) do
        if t == tag then
            table.remove(b.tags, i)
            break
        end
    end
    saveBook(file, b)
end

--- All distinct tags across the library (for future chip filters).
function M.allTags()
    local all = store():readSetting("books") or {}
    local seen, out = {}, {}
    for _, b in pairs(all) do
        for _, t in ipairs(b.tags or {}) do
            local k = t:lower()
            if not seen[k] then
                seen[k] = true
                out[#out + 1] = t
            end
        end
    end
    table.sort(out, function(a, b) return a:lower() < b:lower() end)
    return out
end

--- Manual status override: "complete" | "reading" | nil (= trust sidecar).
function M.statusOverride(file)
    local _, b = bookTable(file)
    return b.status_override
end

function M.setStatusOverride(file, status)
    local _, b = bookTable(file)
    b.status_override = status
    saveBook(file, b)
end

--- Merge helper: effective status given the sidecar-derived one.
function M.effectiveStatus(file, sidecar_status)
    return M.statusOverride(file) or sidecar_status
end

return M
