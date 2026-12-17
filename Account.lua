-- CharSync: track account-wide settings ("Accountweit" tab).
-- Account-wide settings (addon SavedVariables, account-wide WoW options) apply to all chars immediately – there is
-- nothing to transfer, but you want to be able to undo changes. For that CharSync remembers a baseline
-- (CharSyncDB.acctBase) and shows every deviation from it: reset (old value) or accept (new baseline).
-- Only simple values are tracked (toggles, numbers, short texts); large lists and data fields (time, counters,
-- history, cache …) are skipped so that only real settings show up.
local ADDON, CS = ...
local L = CS.L
local ACC = {}
CS.Account = ACC

local SEP = "\001"
local MAX_CHILDREN = 150 -- tables with more entries are data (lists, prices, inventories), not settings
local MAX_ARRAY = 30
local MAX_DEPTH = 8
local MAX_PER_SV = 4000
local MAX_STRING = 120
-- keys that look like game data rather than settings (lowercase, part of the name)
local NOISE = {
    "time",
    "date",
    "last",
    "seen",
    "stamp",
    "count",
    "cache",
    "log",
    "history",
    "version",
    "session",
    "played",
    "money",
    "gold",
    "stat",
    "guid",
    "seed",
    "dump",
    "debug",
    "scan",
    "price",
    "record",
    "archive",
    "queue",
    "recent",
    "backup",
    "progress",
    "achievement",
    "unlocked",
    "death",
    "revision",
    "latest",
    "displaytext",
    "total",
}

-- Work in chunks: when the capture runs in the background (coroutine), it yields the frame after STEP steps
-- so the game does not freeze. Outside a coroutine (tests, ACC.sync) everything runs in one go.
local STEP = 300
local steps = 0
local function Tick()
    steps = steps + 1
    if steps >= STEP then
        steps = 0
        if coroutine.running() then coroutine.yield() end
    end
end

-- keys that hold per-char/realm data in almost all addons (AceDB namespaces, char lists)
local PER_CHAR_KEYS = {
    char = true,
    chars = true,
    characters = true,
    realm = true,
    realms = true,
    faction = true,
    factionrealm = true,
    profilekeys = true,
    class = true,
    race = true,
    toons = true,
    alts = true,
}

local function Noise(key)
    if type(key) ~= "string" then return false end
    local k = key:lower()
    if PER_CHAR_KEYS[k] then return true end
    for _, n in ipairs(NOISE) do
        if k:find(n, 1, true) then return true end
    end
    return false
end

local function Secret(v) return issecretvalue and issecretvalue(v) or false end

-- encode a path part: keep numbers and strings distinguishable so the value can be restored
local function Enc(k) return (type(k) == "number" and "#" or "$") .. tostring(k) end
local function Dec(seg)
    local p, rest = seg:sub(1, 1), seg:sub(2)
    if p == "#" then return tonumber(rest) end
    return rest
end

local function Simple(v)
    local t = type(v)
    if t == "boolean" or t == "number" then return not Secret(v) end
    if t == "string" then return #v <= MAX_STRING and not Secret(v) end
    return false
end

-- Setting or data? Settings have names as keys (showMinimapButton, fontSize). Data is keyed by IDs:
-- numbers, item/quest IDs, char and realm names, links – or it is a long list of entries.
local function IdLike(k)
    if type(k) == "number" then return true end
    if type(k) ~= "string" then return true end
    if k:find("^%-?%d") then return true end -- 12345, "12345", "1:2"
    if k:find("^%u%a+%-%d+%-%x+") then return true end -- GUIDs: "Player-6949-01188C11", "Creature-…"
    if k:find(" %- ") or k:find("[|%[%]]") or k:find(":%d") or k:find("::", 1, true) then return true end -- "Name - Realm", "item:123", "Name::Realm", links (ATT options like "Auto:List" stay)
    if #k > 40 then return true end
    -- per-char data: key with the own name plus realm ("Name-Realm") or the realm name
    local me = UnitName and UnitName("player")
    if type(me) == "string" and me ~= "" and k:find(me .. "-", 1, true) then return true end
    local realm = GetRealmName and GetRealmName()
    if type(realm) == "string" and #realm > 3 and k:find((realm:gsub("%s", "")), 1, true) then return true end
    return false
end

-- table looks like data: many entries with ID keys or many similar sub-entries
local function LooksLikeData(t)
    if #t > MAX_ARRAY then return true end
    local n, ids, sub = 0, 0, 0
    for k, v in pairs(t) do
        n = n + 1
        if IdLike(k) then ids = ids + 1 end
        if type(v) == "table" then sub = sub + 1 end
        if n > 400 then return true end -- no settings table has this many entries
        if n >= 60 and ids / n > 0.5 then return true end -- detected early: keyed by IDs
        Tick()
    end
    if n >= 12 and ids / n > 0.5 then return true end -- keyed by IDs
    if sub > MAX_CHILDREN then return true end -- very many sub-entries (records)
    return false
end

local MAX_TABLES_PER_SV = 1500
local function Flatten(out, prefix, tbl, depth, budget)
    if depth > MAX_DEPTH or budget.n >= MAX_PER_SV then return end
    budget.t = (budget.t or 0) + 1
    if budget.t > MAX_TABLES_PER_SV then
        budget.n = MAX_PER_SV
        return
    end -- huge table: stop here
    if LooksLikeData(tbl) then return end
    for k, v in pairs(tbl) do
        if budget.n >= MAX_PER_SV then return end
        Tick()
        -- numeric keys only in short lists (e.g. colors {r, g, b} as a list), otherwise they are IDs (professions, achievements …)
        local numData = type(k) == "number" and (#tbl == 0 or k > #tbl)
        if (type(k) == "string" or type(k) == "number") and not Noise(k) and not numData and not (type(v) == "table" and IdLike(k)) then
            local id = prefix .. SEP .. Enc(k)
            if Simple(v) then
                out[id] = v
                budget.n = budget.n + 1
            elseif type(v) == "table" then
                Flatten(out, id, v, depth + 1, budget)
            end
        end
    end
end

---------------------------------------------------------------------------------------------------
-- Which account-wide SavedVariables exist? (from the .toc entries of all loaded addons)
---------------------------------------------------------------------------------------------------
local A = C_AddOns or {}
local svInfo -- sv -> { addon = name, title = title }

local function StripCodes(s) return (tostring(s or ""):gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "")) end

local function Meta(name, field)
    local f = A.GetAddOnMetadata or GetAddOnMetadata
    if not f then return nil end
    local ok, v = pcall(f, name, field)
    if ok and type(v) == "string" and v ~= "" then return v end
    return nil
end

-- typical names of saved addon settings (end of the name, lowercase)
local SV_SUFFIX = { "db", "settings", "config", "options", "vars", "variables", "sets", "profiles", "prefs", "saved", "conf" }

local function LooksLikeSVName(name)
    local n = name:lower()
    if n:find("^c_") or n:find("^enum") or n:find("char", 1, true) then return false end -- Blizzard APIs, per-char data
    for _, suf in ipairs(SV_SUFFIX) do
        if #n > #suf and n:sub(-#suf) == suf then return true end
    end
    return false
end

local function IsFrameTable(t)
    if type(rawget(t, 0)) == "userdata" then return true end
    local ok, f = pcall(function() return t.GetObjectType end)
    return ok and type(f) == "function"
end

-- Saved settings never contain functions – addon modules and databases do.
-- Looking at the first entries only is enough and stays fast.
local function HasFunctions(t)
    local n = 0
    for _, v in pairs(t) do
        if type(v) == "function" then return true end
        n = n + 1
        if n > 60 then return false end
    end
    return false
end

-- addon title for a settings name: the addon whose folder name is at the start (longest match)
local function TitleFor(sv, addons)
    local low, best, bestLen = sv:lower(), nil, 0
    for _, a in ipairs(addons) do
        local an = a.name:lower():gsub("[^%w]", "")
        local sn = low:gsub("[^%w]", "")
        if #an >= 3 and sn:sub(1, #an) == an and #an > bestLen then
            best, bestLen = a, #an
        end
    end
    return best and best.title or sv, best and best.name or nil
end

-- Which account-wide SavedVariables exist?
-- 1) "SavedVariables" entry from the .toc (some clients do not return it via GetAddOnMetadata)
-- 2) additionally all global tables with a typical name (…DB, …Config, …Settings, …_Sets, …SavedVariables)
local svDirty = true
function ACC.MarkDirty() svDirty = true end

function ACC.SavedVariables(fresh)
    if svInfo and not svDirty and not fresh then return svInfo end
    svDirty = false
    svInfo = {}
    local num = (A.GetNumAddOns or GetNumAddOns)()
    local info = A.GetAddOnInfo or GetAddOnInfo
    local loaded = A.IsAddOnLoaded or IsAddOnLoaded
    local addons = {}
    for i = 1, num do
        local name = info(i)
        if name and name ~= ADDON and (not loaded or loaded(name)) then
            local title = StripCodes(Meta(name, "Title") or name)
            addons[#addons + 1] = { name = name, title = title }
            local list = Meta(name, "SavedVariables")
            if list then
                for sv in list:gmatch("[^,%s]+") do
                    svInfo[sv] = { addon = name, title = title }
                end
            end
        end
    end
    for k, v in pairs(_G) do
        Tick()
        if
            type(k) == "string"
            and type(v) == "table"
            and not svInfo[k]
            and not k:find("^CharSync")
            and LooksLikeSVName(k)
            and not IsFrameTable(v)
            and not HasFunctions(v)
        then
            local title, addon = TitleFor(k, addons)
            svInfo[k] = { addon = addon, title = title } -- without a matching addon name the table name is shown
        end
    end
    return svInfo
end

---------------------------------------------------------------------------------------------------
-- Capture: addon values + account-wide WoW options
---------------------------------------------------------------------------------------------------
local acctCVarNames
local function AccountCVars(out)
    if not acctCVarNames then
        acctCVarNames = {}
        local getAll = (C_Console and C_Console.GetAllCommands) or ConsoleGetAllCommands
        local cvarType = (Enum and Enum.ConsoleCommandType and Enum.ConsoleCommandType.Cvar) or 0
        if not (getAll and C_CVar and C_CVar.GetCVarInfo) then return end
        local ok, list = pcall(getAll)
        if not ok or type(list) ~= "table" then return end
        for _, info in ipairs(list) do
            Tick()
            local name = info.command
            if info.commandType == cvarType and name and not (CS.CVarBlacklisted and CS.CVarBlacklisted(name)) and not Noise(name) then
                local ok2, value, _, _, isChar, locked, _, readonly = pcall(C_CVar.GetCVarInfo, name)
                if ok2 and value ~= nil and not isChar and not locked and not readonly and Simple(value) then
                    acctCVarNames[#acctCVarNames + 1] = name
                end
            end
        end
    end
    for _, name in ipairs(acctCVarNames) do
        local v = GetCVar(name)
        if v ~= nil and Simple(v) then out["cvar" .. SEP .. name] = v end
    end
end

local function DoCapture()
    local out = {}
    for sv in pairs(ACC.SavedVariables()) do
        local t = _G[sv]
        if type(t) == "table" then
            Flatten(out, "sv" .. SEP .. sv, t, 1, { n = 0 })
        elseif Simple(t) then
            out["sv" .. SEP .. sv] = t
        end
    end
    AccountCVars(out)
    -- positions of all moved frames (WoW stores them per char): this way every move can be undone
    if CS.ScanPlacedFrames then
        local ok, frames = pcall(CS.ScanPlacedFrames)
        if ok and type(frames) == "table" then
            for name, p in pairs(frames) do
                out["frame" .. SEP .. name] = ("%s|%s|%s|%.1f|%.1f"):format(p.point, p.rel, p.relPoint, p.x or 0, p.y or 0)
            end
        end
    end
    return out
end

local function Copy(t)
    local c = {}
    for k, v in pairs(t) do
        c[k] = v
    end
    return c
end

ACC.sync = false -- tests: everything immediately instead of in the background
ACC.MAX_AGE = 20 -- seconds until a capture counts as stale
local cache, cacheAt = nil, -1000
local job, waiters = nil, {}

local function Now() return GetTime and GetTime() or 0 end

-- capture immediately (tests, explicitly fresh)
function ACC.Capture(fresh)
    if not fresh and cache and Now() - cacheAt < ACC.MAX_AGE then return cache end
    if fresh then ACC.SavedVariables(true) end
    cache, cacheAt = DoCapture(), Now()
    return cache
end

-- capture in the background; cb(out) is called when done
function ACC.Request(cb)
    if cb then waiters[#waiters + 1] = cb end
    if ACC.sync or not (coroutine and C_Timer and C_Timer.After) then
        ACC.Capture(true)
        local list = waiters
        waiters = {}
        for _, f in ipairs(list) do
            f(cache)
        end
        return
    end
    if job then return end
    job = coroutine.create(function() return DoCapture() end)
    local function Step()
        local ok, res = coroutine.resume(job)
        if not ok then
            job = nil
            waiters = {}
            CS.Print(L["|cffff6060Nicht übernommen:|r %s (%s)"]:format(L["Accountweite Einstellungen"], tostring(res)))
            return
        end
        if coroutine.status(job) == "dead" then
            job = nil
            cache, cacheAt = res, Now()
            local list = waiters
            waiters = {}
            for _, f in ipairs(list) do
                f(cache)
            end
        else
            C_Timer.After(0, Step)
        end
    end
    Step()
end

function ACC.Busy() return job ~= nil end

-- frame is dragged for the first time and was not captured at login: add the position before as baseline
function ACC.NoteFrameBefore(name, p)
    local base = CS.db and CS.db.trackAccount and CS.db.acctBase
    if not (base and base.data and p) then return end
    local id = "frame" .. SEP .. name
    if base.data[id] == nil then base.data[id] = ("%s|%s|%s|%.1f|%.1f"):format(p.point, p.rel, p.relPoint, p.x or 0, p.y or 0) end
    ACC.Invalidate()
end
function ACC.Invalidate() cacheAt = -1000 end

---------------------------------------------------------------------------------------------------
-- Remember baseline, deviations, reset, accept
---------------------------------------------------------------------------------------------------
function ACC.Base() return CS.db and CS.db.acctBase end

local baseRequested = false
function ACC.SaveBase(cb)
    if baseRequested then return end
    baseRequested = true
    ACC.Invalidate()
    ACC.Request(function(out)
        baseRequested = false
        CS.db.acctBase = { time = time(), data = Copy(out) }
        if cb then cb() end
        if CS.UI then CS.UI.Refresh() end
    end)
end

-- first baseline: when the checkbox is ticked or shortly after login
function ACC.EnsureBase()
    if CS.db and not CS.db.acctBase then ACC.SaveBase() end
end

local function Split(id)
    local parts = {}
    for seg in (id .. SEP):gmatch("(.-)" .. SEP) do
        parts[#parts + 1] = seg
    end
    return parts
end

-- write the value back into the addon table (create missing intermediate tables; nil deletes the key)
local function WriteValue(id, value)
    local parts = Split(id)
    if parts[1] == "cvar" then
        SetCVar(parts[2], value == nil and GetCVarDefault and GetCVarDefault(parts[2]) or value)
        return
    end
    if parts[1] == "frame" then
        local f = _G[parts[2]]
        if type(f) ~= "table" or not f.SetPoint then error(L["Fenster nicht gefunden"]) end
        if value == nil then
            if f.SetUserPlaced then f:SetUserPlaced(false) end -- never moved before: default position after reload
            return
        end
        local point, rel, relPoint, x, y = tostring(value):match("^(.-)|(.-)|(.-)|(.-)|(.-)$")
        CS.PlaceFrame(f, parts[2], point, rel, relPoint, tonumber(x) or 0, tonumber(y) or 0)
        return
    end
    local sv = parts[2]
    if #parts == 2 then
        _G[sv] = value
        return
    end
    if type(_G[sv]) ~= "table" then _G[sv] = {} end
    local t = _G[sv]
    local chain = {}
    for i = 3, #parts - 1 do
        local k = Dec(parts[i])
        if type(t[k]) ~= "table" then t[k] = {} end
        chain[#chain + 1] = { t, k }
        t = t[k]
    end
    t[Dec(parts[#parts])] = value
    if value == nil then
        for i = #chain, 1, -1 do
            local parent, k = chain[i][1], chain[i][2]
            if next(parent[k]) == nil then
                parent[k] = nil
            else
                break
            end
        end
    end
end

-- Apply immediately: addons often read their settings only on load. For known cases CharSync pokes the addon
-- directly; otherwise the reload hint stays. Each entry returns true if it applied the value.
local LIVE = {
    -- minimap icons of all addons using the LibDBIcon library: set position/visibility again
    function(parts)
        local key = Dec(parts[#parts])
        if key ~= "minimapPos" and key ~= "hide" then return false end
        local DBIcon = LibStub and LibStub("LibDBIcon-1.0", true)
        if not (DBIcon and DBIcon.GetButtonList and DBIcon.Refresh) then return false end
        for _, name in ipairs(DBIcon:GetButtonList() or {}) do
            pcall(DBIcon.Refresh, DBIcon, name)
        end
        return true
    end,
    -- WoW options take effect immediately
    function(parts) return parts[1] == "cvar" end,
    -- frame positions are set directly
    function(parts) return parts[1] == "frame" end,
}

local function ApplyLive(id)
    local parts = Split(id)
    for _, f in ipairs(LIVE) do
        local ok, done = pcall(f, parts)
        if ok and done then return true end
    end
    return false
end

local function Show(v, id)
    if id and id:find("^frame" .. SEP) then
        if v == nil then return L["Standardposition"] end
        local ang = CS.IconAngle and CS.IconAngle(tostring(v))
        if ang then return ("%d°"):format(math.floor(ang + 0.5) % 360) end
        local x, y = tostring(v):match("|([^|]*)|([^|]*)$")
        return ("%d, %d"):format(tonumber(x) or 0, tonumber(y) or 0)
    end
    if v == nil then return L["(nicht gesetzt)"] end
    if type(v) == "boolean" then return v and L["An"] or L["Aus"] end
    if type(v) == "number" then
        if v == math.floor(v) then return tostring(v) end
        return ("%.2f"):format(v)
    end
    return tostring(v)
end

-- display: addon title and readable path (omit AceDB profile levels)
local function Describe(id)
    local parts = Split(id)
    if parts[1] == "cvar" then
        local name = parts[2]
        return L["WoW-Optionen (accountweit)"], CS.CVarLabel and CS.CVarLabel(name) or name, name
    end
    if parts[1] == "frame" then
        local label = CS.FrameLabel(parts[2])
        if CS.minimapFrames[parts[2]] or parts[2]:find("^LibDBIcon%d*_") then return L["Minimap-Icons"], label, parts[2] end
        return L["Fensterpositionen"], label, parts[2]
    end
    local sv = parts[2]
    local info = ACC.SavedVariables()[sv]
    local group = info and info.title or sv
    local segs = {}
    local i = 3
    if Dec(parts[3] or "") == "profiles" and parts[4] then i = 5 end -- AceDB: profiles › <profile> › …
    for j = i, #parts do
        local k = Dec(parts[j])
        segs[#segs + 1] = type(k) == "number" and ("[" .. k .. "]") or tostring(k)
    end
    if #segs == 0 then segs[1] = sv end
    return group, table.concat(segs, " › "), sv
end

function ACC.Label(id)
    local ok, group, label = pcall(Describe, id)
    if not ok then return tostring(id) end
    return tostring(group) .. " › " .. tostring(label)
end

function ACC.Diff()
    local base = ACC.Base()
    local items = {}
    if not base or not base.data then return items end
    local now = cache
    if not now or Now() - cacheAt >= ACC.MAX_AGE then
        if ACC.sync then
            now = ACC.Capture(true)
        else
            ACC.Request(function()
                if CS.UI then CS.UI.Refresh() end
            end)
            if not now then return nil end
        end
    end
    local ids, seen = {}, {}
    for id in pairs(base.data) do
        ids[#ids + 1] = id
        seen[id] = true
    end
    -- tables that already existed at login (all ancestors of the remembered entries)
    local existed = {}
    for id in pairs(base.data) do
        local p = id
        while true do
            local cut = p:match("^(.*)" .. SEP .. "[^" .. SEP .. "]*$")
            if not cut or existed[cut] then break end
            existed[cut] = true
            p = cut
        end
    end
    for id in pairs(now) do
        if not seen[id] then ids[#ids + 1] = id end
    end
    -- newly created subtables: topmost new table per entry and how many values it holds
    local function Parent(x) return x:match("^(.*)" .. SEP .. "[^" .. SEP .. "]*$") end
    local function FreshTop(id)
        local top, p = nil, Parent(id)
        while p and not existed[p] do
            top = p
            p = Parent(p)
        end
        return top
    end
    local freshCount = {}
    for id in pairs(now) do
        if base.data[id] == nil and not id:find("^frame" .. SEP) then
            local top = FreshTop(id)
            if top then freshCount[top] = (freshCount[top] or 0) + 1 end
        end
    end
    for _, id in ipairs(ids) do
        local old, cur = base.data[id], now[id]
        if id:find("^frame" .. SEP) and (CS.IsPooledName(Split(id)[2]) or CS.SkipFrameName(Split(id)[2] or "")) then
            old, cur = nil, nil
        end -- markers: never show
        -- whole new record (e.g. ATT creates a window with background, colors … when moved): no noise.
        -- Small new tables (e.g. a position {x, y}) stay visible and resettable.
        local top = old == nil and not id:find("^frame" .. SEP) and FreshTop(id) or nil
        local freshTable = top ~= nil and (freshCount[top] or 0) > 6
        -- minimap icons: same angle = same spot (the distance to the center depends only on the minimap size)
        if old ~= nil and cur ~= nil and id:find("^frame" .. SEP) and CS.IconAngle then
            local a, b = CS.IconAngle(tostring(old)), CS.IconAngle(tostring(cur))
            if a and b and CS.SameAngle(a, b) then old = cur end
        end
        if not freshTable and CS.Ser(old) ~= CS.Ser(cur) and not (CS.db.excluded and CS.db.excluded["acct:" .. id]) then
            local group, label, tech = Describe(id)
            items[#items + 1] = {
                id = id,
                key = "acct:" .. id,
                group = group,
                label = label,
                tech = tech,
                acct = true,
                old = Show(old, id),
                cur = Show(cur, id),
                oldValue = old,
                curValue = cur,
            }
        end
    end
    table.sort(items, function(a, b)
        if a.group ~= b.group then return a.group < b.group end
        return a.label < b.label
    end)
    return items
end

local function ReloadHint() StaticPopup_Show("CHARSYNC_RELOAD") end

-- Related frames/icons of an addon value: all frame entries whose name starts with the same word as the
-- addon's settings table (e.g. table "XyzDB" -> frames "XyzMinimapButton", "XyzMainFrame").
-- Many addons read their saved position only on load; setting the frame itself too makes it visible immediately.
local SV_STRIP =
    { "savedvariables", "settings", "config", "options", "profiles", "variables", "_sets", "sets", "vars", "prefs", "saved", "conf", "db" }
local function SVStem(sv)
    local s = sv:lower()
    for _, suf in ipairs(SV_STRIP) do
        if #s > #suf + 3 and s:sub(-#suf) == suf then
            s = s:sub(1, -#suf - 1)
            break
        end
    end
    s = s:gsub("[%d_]+$", "")
    return s
end

-- Saved angle of a minimap icon in the addon settings: settings table whose stem matches the start of the
-- icon name (XyzDB -> XyzMinimapButton), in it numbers named angle/minimapPos under a "minimap" path.
-- Many addons read this angle only on load – without writing it too, a reset would only last until the next reload.
local ANGLE_KEYS = { angle = true, minimappos = true, minimapangle = true, pos = true, position = true, degree = true, degrees = true }
function ACC.WriteIconAngle(frameName, deg)
    if type(frameName) ~= "string" then return 0 end
    local lname, n = frameName:lower(), 0
    for sv in pairs(ACC.SavedVariables() or {}) do
        local stem = SVStem(sv)
        local t = _G[sv]
        if #stem >= 5 and lname:sub(1, #stem) == stem and type(t) == "table" then
            local visited = 0
            local function walk(tbl, depth, minimapPath)
                if depth > 4 or visited > 300 then return end
                visited = visited + 1
                for k, v in pairs(tbl) do
                    if type(k) == "string" then
                        local lk = k:lower()
                        local mm = minimapPath or lk:find("minimap", 1, true) ~= nil
                        if type(v) == "number" and ANGLE_KEYS[lk] and (mm or lk:find("minimap", 1, true)) then
                            tbl[k] = deg
                            n = n + 1
                        elseif type(v) == "table" then
                            walk(v, depth + 1, mm)
                        end
                    end
                end
            end
            walk(t, 1, false)
        end
    end
    if n > 0 then ACC.Invalidate() end
    return n
end

-- only values that look like a position (otherwise e.g. a sound toggle would also reset the moved icon)
local POS_WORDS = { "pos", "angle", "point", "anchor", "minimap", "offset" }
local function LooksLikePosition(parts)
    for i = 3, #parts do
        local k = tostring(Dec(parts[i])):lower()
        if k == "x" or k == "y" then return true end
        for _, w in ipairs(POS_WORDS) do
            if k:find(w, 1, true) then return true end
        end
    end
    return false
end

function ACC.LinkedFrames(item)
    local parts = Split(item.id)
    if parts[1] ~= "sv" or not LooksLikePosition(parts) then return {} end
    local stem = SVStem(parts[2])
    if #stem < 5 then return {} end
    local out = {}
    for _, it in ipairs(ACC.Diff() or {}) do
        if it.id:find("^frame" .. SEP) then
            local fname = Split(it.id)[2] or ""
            if fname:lower():sub(1, #stem) == stem then out[#out + 1] = it end
        end
    end
    return out
end

function ACC.Reset(item, quiet, noLinked)
    if InCombatLockdown() then
        CS.Print(L["Im Kampf nicht möglich."])
        return false
    end
    local linked = (not noLinked) and ACC.LinkedFrames(item) or {}
    local ok, err = pcall(WriteValue, item.id, item.oldValue)
    if cache then cache[item.id] = item.oldValue end
    if not ok then
        CS.Print(L["|cffff6060Nicht übernommen:|r %s (%s)"]:format(item.label, tostring(err)))
        return false
    end
    local live = ApplyLive(item.id)
    -- reset related frames/icons too: then the change is visible immediately
    for _, fr in ipairs(linked) do
        if pcall(WriteValue, fr.id, fr.oldValue) then
            if cache then cache[fr.id] = fr.oldValue end
            live = true
        end
    end
    if not quiet then
        CS.Print(L["„%s“ zurückgesetzt."]:format(item.label))
        if not live then ReloadHint() end
    end
    return true, live
end

function ACC.Accept(item)
    local base = ACC.Base()
    if not base then return end
    base.data[item.id] = item.curValue
end

-- reset several settings (all or only selected ones)
function ACC.ResetItems(list)
    local n, needReload = 0, false
    for _, it in ipairs(list or {}) do
        local ok, live = ACC.Reset(it, true)
        if ok then
            n = n + 1
            if not live then needReload = true end
        end
    end
    CS.Print(L["%d Einstellung(en) zurückgesetzt."]:format(n))
    if needReload then ReloadHint() end
end

function ACC.ResetAll() ACC.ResetItems(ACC.Diff()) end
