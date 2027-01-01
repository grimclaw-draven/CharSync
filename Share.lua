-- CharSync: export templates as a text string and import them on another PC or account.
-- Format: "CS1" .. method .. ":" .. Base64(payload); method "D" = Deflate via C_EncodingUtil, "R" = uncompressed.
-- The payload uses an own serializer; imported text is parsed, never run as code.
local _, CS = ...
local L = CS.L
local SH = {}
CS.Share = SH

local PREFIX = "CS1"
local MAX_DEPTH = 64
local MAX_ITEMS = 500000

---------------------------------------------------------------------------------------------------
-- Serializer: s<len>:<bytes>  n<number>;  t / f  { key value ... }
---------------------------------------------------------------------------------------------------
local function Serialize(v, out, seen)
    local t = type(v)
    if t == "string" then
        out[#out + 1] = "s" .. #v .. ":" .. v
    elseif t == "number" then
        if v ~= v or v == math.huge or v == -math.huge then error("number out of range") end
        out[#out + 1] = ("n%.17g;"):format(v)
    elseif t == "boolean" then
        out[#out + 1] = v and "t" or "f"
    elseif t == "table" then
        if seen[v] then error("table cycle") end
        seen[v] = true
        out[#out + 1] = "{"
        for k, val in pairs(v) do
            local kt, vt = type(k), type(val)
            if (kt == "string" or kt == "number") and (vt == "string" or vt == "number" or vt == "boolean" or vt == "table") then
                Serialize(k, out, seen)
                Serialize(val, out, seen)
            end
        end
        out[#out + 1] = "}"
        seen[v] = nil
    else
        error("unsupported type " .. t)
    end
end

function SH.Serialize(v)
    local out = {}
    Serialize(v, out, {})
    return table.concat(out)
end

-- Returns the value or nil, error. Accepts only the complete string (no trailing data).
function SH.Deserialize(s)
    if type(s) ~= "string" then return nil, "no text" end
    local pos, items = 1, 0
    local function read(depth)
        if depth > MAX_DEPTH then error("too deep") end
        items = items + 1
        if items > MAX_ITEMS then error("too large") end
        local c = s:sub(pos, pos)
        if c == "s" then
            local colon = s:find(":", pos + 1, true)
            local len = colon and tonumber(s:sub(pos + 1, colon - 1))
            if not len or len < 0 or len % 1 ~= 0 or colon + len > #s then error("bad string") end
            local v = s:sub(colon + 1, colon + len)
            pos = colon + len + 1
            return v
        elseif c == "n" then
            local semi = s:find(";", pos + 1, true)
            local v = semi and tonumber(s:sub(pos + 1, semi - 1))
            if not v then error("bad number") end
            pos = semi + 1
            return v
        elseif c == "t" or c == "f" then
            pos = pos + 1
            return c == "t"
        elseif c == "{" then
            pos = pos + 1
            local tbl = {}
            while s:sub(pos, pos) ~= "}" do
                if pos > #s then error("unexpected end") end
                local k = read(depth + 1)
                if type(k) ~= "string" and type(k) ~= "number" then error("bad key") end
                tbl[k] = read(depth + 1)
            end
            pos = pos + 1
            return tbl
        end
        error("unexpected data")
    end
    local ok, res = pcall(read, 1)
    if not ok then return nil, tostring(res) end
    if pos ~= #s + 1 then return nil, "trailing data" end
    return res
end

---------------------------------------------------------------------------------------------------
-- Base64 (standard alphabet, without bit operations)
---------------------------------------------------------------------------------------------------
local B64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
local B64INDEX = {}
for i = 1, 64 do
    B64INDEX[B64:byte(i)] = i - 1
end

function SH.EncodeBase64(s)
    local out = {}
    for i = 1, #s, 3 do
        local a, b, c = s:byte(i, i + 2)
        local n = a * 65536 + (b or 0) * 256 + (c or 0)
        local c1, c2 = math.floor(n / 262144) % 64, math.floor(n / 4096) % 64
        local c3, c4 = math.floor(n / 64) % 64, n % 64
        out[#out + 1] = B64:sub(c1 + 1, c1 + 1)
            .. B64:sub(c2 + 1, c2 + 1)
            .. (b and B64:sub(c3 + 1, c3 + 1) or "=")
            .. (c and B64:sub(c4 + 1, c4 + 1) or "=")
    end
    return table.concat(out)
end

function SH.DecodeBase64(s)
    s = s:gsub("%s", "")
    if #s % 4 ~= 0 or s:find("[^%w%+/=]") or s:find("=[^=]") then return nil end
    local out = {}
    for i = 1, #s, 4 do
        local n, pad = 0, 0
        for j = i, i + 3 do
            local ch = s:byte(j)
            local v = B64INDEX[ch]
            if ch == 61 then -- "="
                pad = pad + 1
                v = 0
            elseif not v then
                return nil
            end
            n = n * 64 + v
        end
        local a, b, c = math.floor(n / 65536) % 256, math.floor(n / 256) % 256, n % 256
        out[#out + 1] = string.char(a) .. (pad < 2 and string.char(b) or "") .. (pad < 1 and string.char(c) or "")
    end
    return table.concat(out)
end

---------------------------------------------------------------------------------------------------
-- Compression from the game, when this client has it
---------------------------------------------------------------------------------------------------
local function Codec()
    local E = C_EncodingUtil
    local method = Enum and Enum.CompressionMethod and Enum.CompressionMethod.Deflate
    if type(E) == "table" and type(E.CompressString) == "function" and type(E.DecompressString) == "function" and method then
        return E, method
    end
end

local function Compress(s)
    local E, method = Codec()
    if not E then return nil end
    local ok, res = pcall(E.CompressString, s, method)
    if ok and type(res) == "string" then return res end
end

local function Decompress(s)
    local E, method = Codec()
    if not E then return nil end
    local ok, res = pcall(E.DecompressString, s, method)
    if ok and type(res) == "string" then return res end
end

---------------------------------------------------------------------------------------------------
-- Export
---------------------------------------------------------------------------------------------------
local TEMPLATE_FIELDS = { "source", "sourceName", "sourceRealm", "class", "classLocal", "time", "origTime", "data" }

local function CopyTemplate(tpl)
    local t = {}
    for _, f in ipairs(TEMPLATE_FIELDS) do
        t[f] = tpl[f]
    end
    return t
end

-- parts = { general = bool, class = bool (this char's class), allClasses = bool }
-- Returns the string, or nil and a message for the player.
function SH.Export(parts)
    local db = CS.db
    local payload = { v = 1, app = "CharSync", time = time(), classes = {} }
    local count = 0
    if parts.general and type(db.template) == "table" then
        payload.general = CopyTemplate(db.template)
        count = count + 1
    end
    for class, tpl in pairs(db.classTemplates or {}) do
        if type(tpl) == "table" and (parts.allClasses or (parts.class and class == CS.PlayerClass())) then
            payload.classes[class] = CopyTemplate(tpl)
            count = count + 1
        end
    end
    if count == 0 then return nil, L["Keine Vorlage zum Exportieren ausgewählt."] end
    local ok, raw = pcall(SH.Serialize, payload)
    if not ok then return nil, L["Export fehlgeschlagen: %s"]:format(tostring(raw)) end
    local packed = Compress(raw)
    if packed then return PREFIX .. "D:" .. SH.EncodeBase64(packed) end
    return PREFIX .. "R:" .. SH.EncodeBase64(raw)
end

---------------------------------------------------------------------------------------------------
-- Import
---------------------------------------------------------------------------------------------------
-- Keeps only known sections of the right scope; nil when nothing usable is left.
local function CleanTemplate(tpl, scope, class)
    if type(tpl) ~= "table" or type(tpl.data) ~= "table" then return nil end
    if scope == "class" and tpl.class ~= class then return nil end
    local data, any = {}, false
    for m, v in pairs(tpl.data) do
        local def = type(m) == "string" and CS.MODULES[m]
        if def and def.scope == scope then
            data[m] = v
            any = true
        end
    end
    if not any then return nil end
    local function str(v) return type(v) == "string" and v or nil end
    return {
        source = str(tpl.source) or "?",
        sourceName = str(tpl.sourceName),
        sourceRealm = str(tpl.sourceRealm),
        class = str(tpl.class),
        classLocal = str(tpl.classLocal),
        origTime = type(tpl.origTime) == "number" and tpl.origTime or (type(tpl.time) == "number" and tpl.time or nil),
        data = data,
    }
end

-- Returns { general = tpl?, classes = {CLASS = tpl}, count, time } or nil and a message for the player.
function SH.Parse(text)
    if type(text) ~= "string" then return nil, L["Kein gültiger CharSync-Text."] end
    text = text:gsub("%s", "")
    if text == "" then return nil, nil end
    local method, body = text:match("^" .. PREFIX .. "([DR]):(.+)$")
    if not method then return nil, L["Kein gültiger CharSync-Text."] end
    local raw = SH.DecodeBase64(body)
    if not raw then return nil, L["Der Text ist unvollständig oder beschädigt."] end
    if method == "D" then
        if not Codec() then return nil, L["Dieser Text ist komprimiert, das Spiel bietet hier aber keine Entpackung an."] end
        raw = Decompress(raw)
        if not raw then return nil, L["Der Text ist unvollständig oder beschädigt."] end
    end
    local payload = SH.Deserialize(raw)
    if type(payload) ~= "table" or payload.app ~= "CharSync" then return nil, L["Der Text ist unvollständig oder beschädigt."] end
    if payload.v ~= 1 then return nil, L["Dieser Text stammt aus einer neueren CharSync-Version."] end
    local res = { classes = {}, count = 0, time = type(payload.time) == "number" and payload.time or nil }
    res.general = CleanTemplate(payload.general, "general")
    if res.general then res.count = res.count + 1 end
    if type(payload.classes) == "table" then
        for class, tpl in pairs(payload.classes) do
            if type(class) == "string" and class:find("^[A-Z]+$") then
                res.classes[class] = CleanTemplate(tpl, "class", class)
                if res.classes[class] then res.count = res.count + 1 end
            end
        end
    end
    if res.count == 0 then return nil, L["Der Text enthält keine Vorlage."] end
    return res
end

-- Stores the parsed templates. They get the import time, so every char on this account is asked once;
-- template chars of the imported parts are cleared (otherwise automatic saving would overwrite the import).
function SH.Store(res)
    local db, now = CS.db, time()
    local function prep(tpl)
        tpl.time = now
        tpl.imported = true
        return tpl
    end
    if res.general then
        db.template = prep(res.general)
        db.master = nil
    end
    for class, tpl in pairs(res.classes) do
        db.classTemplates[class] = prep(tpl)
        db.classMaster[class] = nil
    end
    CS.Print(L["%d Vorlage(n) importiert."]:format(res.count))
end
