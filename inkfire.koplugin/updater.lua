--[[
InkFire — updater.lua
In-plugin update check against the GitHub repo (Bookshelf-plugin idea, our
implementation). Conservative by design: we CHECK and show the changelog;
installing stays a deliberate act (Transfer page or deploy script), so a bad
download can never brick the reading device.

  - manual: Settings → "Check for updates"
  - optional: check on wake when WiFi is already up, at most once a day
--]]

local UIManager   = require("ui/uimanager")
local InfoMessage = require("ui/widget/infomessage")
local logger      = require("logger")
local _           = require("gettext")
local T           = require("ffi/util").template

local M = {}

M.REPO     = "EthicalHacker92/inkfire"
M.RAW_META = "https://raw.githubusercontent.com/EthicalHacker92/inkfire/main/inkfire.koplugin/_meta.lua"
M.RAW_LOG  = "https://raw.githubusercontent.com/EthicalHacker92/inkfire/main/CHANGELOG.md"

local function localVersion()
    local ok, meta = pcall(require, "plugins/inkfire.koplugin/_meta")
    return ok and meta and meta.version or "0"
end

local function httpGet(url)
    local ok, body = pcall(function()
        local https  = require("ssl.https")
        local ltn12  = require("ltn12")
        local sink   = {}
        local _r, code = https.request{
            url = url,
            sink = ltn12.sink.table(sink),
            -- e-ink devices on flaky WiFi: keep it short, fail politely
            timeout = 10,
        }
        if code ~= 200 then return nil end
        return table.concat(sink)
    end)
    if ok then return body end
    return nil
end

--- "3.1.0" → {3,1,0}; tolerant of missing parts.
local function parseVer(v)
    local out = {}
    for n in tostring(v):gmatch("%d+") do out[#out + 1] = tonumber(n) end
    while #out < 3 do out[#out + 1] = 0 end
    return out
end

local function newer(remote, local_)
    local r, l = parseVer(remote), parseVer(local_)
    for i = 1, 3 do
        if r[i] ~= l[i] then return r[i] > l[i] end
    end
    return false
end

--- Blocking check (call from a user action or a scheduled tick).
--- cb(result) where result = { ok, latest, current, is_new, changelog|nil, err|nil }
function M.check(cb)
    local current = localVersion()
    local body = httpGet(M.RAW_META)
    if not body then
        cb{ ok = false, current = current, err = _("Couldn't reach GitHub. Is WiFi on?") }
        return
    end
    local latest = body:match('version%s*=%s*"([^"]+)"')
    if not latest then
        cb{ ok = false, current = current, err = _("Couldn't read the remote version.") }
        return
    end
    local result = {
        ok = true, current = current, latest = latest,
        is_new = newer(latest, current),
    }
    if result.is_new then
        result.changelog = httpGet(M.RAW_LOG)
    end
    cb(result)
end

--- User-facing flow with dialogs.
function M.checkInteractive()
    UIManager:show(InfoMessage:new{ text = _("Checking for updates…"), timeout = 1 })
    -- run on next tick so the info message paints first
    UIManager:nextTick(function()
        M.check(function(r)
            if not r.ok then
                UIManager:show(InfoMessage:new{ text = r.err, timeout = 4 })
                return
            end
            if not r.is_new then
                UIManager:show(InfoMessage:new{
                    text = T(_("InkFire %1 — you're up to date."), r.current),
                    timeout = 3,
                })
                return
            end
            local text = T(_("InkFire %1 is available (you have %2).\n\nGet it: run scripts/deploy-to-kobo.sh from the repo, or update through the dashboard.\n\n%3"),
                r.latest, r.current,
                r.changelog and r.changelog:sub(1, 2000) or _("(no changelog found)"))
            local TextViewer = require("ui/widget/textviewer")
            UIManager:show(TextViewer:new{
                title = _("Update available"),
                text = text,
            })
        end)
    end)
end

--- Wake-time check: only if enabled, online already, and ≥ 20h since last.
function M.maybeCheckOnWake()
    if not G_reader_settings:isTrue("inkfire_update_on_wake") then return end
    local NetworkMgr = require("ui/network/manager")
    if not NetworkMgr:isOnline() then return end
    local last = G_reader_settings:readSetting("inkfire_update_last_check") or 0
    local now = os.time()
    if now - last < 20 * 3600 then return end
    G_reader_settings:saveSetting("inkfire_update_last_check", now)
    M.check(function(r)
        if r.ok and r.is_new then
            UIManager:show(InfoMessage:new{
                text = T(_("InkFire %1 is available. Check Settings → InkFire for details."), r.latest),
                timeout = 5,
            })
        end
    end)
end

return M
