-- ForeverEventLog: Core/SecretGuard.lua
-- WoW Forever (1.60.1 / 现代 12.0 引擎) Secret Value 安全防护层
-- 在副本/战斗锁定期间，部分 API 返回值可能为 Secret Value，
-- 直接比较、拼接或作为 table key 会抛出 Lua 异常；本模块统一做拦截、降级与计数。

local _, NS = ...
NS = NS or {}

local SecretGuard = {}

-- 统计被 Secret 机制拦截的次数，方便 /fel diag 排查
SecretGuard.stats = {
    totalBlocked = 0,
    bySource = {},
}

function SecretGuard.ResetStats()
    SecretGuard.stats.totalBlocked = 0
    for k in pairs(SecretGuard.stats.bySource) do
        SecretGuard.stats.bySource[k] = nil
    end
end

local function recordBlock(source)
    SecretGuard.stats.totalBlocked = SecretGuard.stats.totalBlocked + 1
    if source then
        SecretGuard.stats.bySource[source] = (SecretGuard.stats.bySource[source] or 0) + 1
    end
end

-- 判断单个值是否为 Secret Value（兼容非 12.0 / 离线单测环境）
function SecretGuard.IsSecret(value)
    if value == nil then
        return false
    end
    local fnIsSecret = _G and _G.issecretvalue
    if type(fnIsSecret) == "function" then
        local ok, res = pcall(fnIsSecret, value)
        if ok and res then
            return true
        end
    end
    local fnCanAccess = _G and _G.canaccessvalue
    if type(fnCanAccess) == "function" then
        local ok, accessible = pcall(fnCanAccess, value)
        if ok and accessible == false then
            return true
        end
    end
    return false
end

-- 判断表是否为 Secret Table（WoW 12.0+ issecrettable / canaccesstable）
function SecretGuard.IsSecretTable(value)
    if value == nil then
        return false
    end
    if SecretGuard.IsSecret(value) then
        return true
    end
    local fnIsSecretTable = _G and _G.issecrettable
    if type(fnIsSecretTable) == "function" then
        local ok, res = pcall(fnIsSecretTable, value)
        if ok and res then
            return true
        end
    end
    local fnCanAccessTable = _G and _G.canaccesstable
    if type(fnCanAccessTable) == "function" then
        local ok, accessible = pcall(fnCanAccessTable, value)
        if ok and accessible == false then
            return true
        end
    end
    return false
end

-- 安全读取值：若是 Secret 则返回 fallback 并记录统计
function SecretGuard.SafeValue(value, fallback, source)
    if SecretGuard.IsSecret(value) then
        recordBlock(source or "unknown")
        return fallback, true
    end
    return value, false
end

-- 安全转布尔：防止对 Secret Boolean 执行 if / not / and / or 触发 taint 报错
function SecretGuard.SafeBool(value, fallback, source)
    local v, isSecret = SecretGuard.SafeValue(value, nil, source)
    if isSecret or v == nil then
        return (fallback and true or false), isSecret
    end
    return (v and true or false), false
end

-- 安全读取表：若是 Secret Table 或非 table 则返回 nil
function SecretGuard.SafeTable(value, source)
    if value == nil then
        return nil, false
    end
    if SecretGuard.IsSecretTable(value) then
        recordBlock(source or "table")
        return nil, true
    end
    if type(value) ~= "table" then
        return nil, false
    end
    return value, false
end

-- 安全转字符串：防止对 Secret Value 执行 tostring/拼接报错
function SecretGuard.SafeString(value, fallback, source)
    local v, isSecret = SecretGuard.SafeValue(value, nil, source)
    if isSecret or v == nil then
        return fallback or "", isSecret
    end
    local ok, str = pcall(tostring, v)
    if not ok then
        recordBlock(source or "tostring")
        return fallback or "", true
    end
    return str, false
end

-- 安全转数字
function SecretGuard.SafeNumber(value, fallback, source)
    local v, isSecret = SecretGuard.SafeValue(value, nil, source)
    if isSecret or v == nil then
        return fallback or 0, isSecret
    end
    local ok, num = pcall(tonumber, v)
    if not ok or num == nil then
        return fallback or 0, isSecret
    end
    return num, false
end

-- 安全检查单位身份是否受限（WoW 12.0+ C_Secrets.ShouldUnitIdentityBeSecret）
function SecretGuard.IsUnitIdentitySecret(unit)
    local cSecrets = _G and _G.C_Secrets
    if type(cSecrets) == "table" and type(cSecrets.ShouldUnitIdentityBeSecret) == "function" then
        local ok, restricted = pcall(cSecrets.ShouldUnitIdentityBeSecret, unit)
        if ok and restricted then
            recordBlock("unit_identity")
            return true
        end
    end
    return false
end

-- 探测当前客户端能力快照（用于启动日志）
function SecretGuard.GetCapabilities()
    return {
        hasIsSecretValue      = type(_G and _G.issecretvalue) == "function",
        hasCanAccessValue     = type(_G and _G.canaccessvalue) == "function",
        hasCSecrets           = type(_G and _G.C_Secrets) == "table",
        hasCUnitAuras         = type(_G and _G.C_UnitAuras) == "table",
        hasCombatLogAPI       = type(_G and _G.CombatLogGetCurrentEventInfo) == "function",
        hasCChatInfo          = type(_G and _G.C_ChatInfo) == "table",
    }
end

NS.SecretGuard = SecretGuard
return SecretGuard
