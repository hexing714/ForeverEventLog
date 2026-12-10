-- ForeverEventLog: Core/RosterTracker.lua
-- 维护玩家本人及当前小队/团队成员的快速索引（按 unitId / GUID / 标准化角色名）
-- 兼容 WoW Forever 16001 / 12.0 Secret Value 身份锁定。

local _, NS = ...
NS = NS or {}

local SecretGuard = NS.SecretGuard

local RosterTracker = {}
RosterTracker.__index = RosterTracker

-- 标准化角色名：去除跨服后缀 "-服务器名"，兼容 nil / Secret
function RosterTracker.NormalizeName(name)
    if name == nil then
        return nil
    end
    local safe, isSecret = SecretGuard.SafeString(name, "", "roster_name")
    if isSecret or safe == "" then
        return nil
    end
    local dash = string.find(safe, "-", 1, true)
    if dash then
        return string.sub(safe, 1, dash - 1)
    end
    return safe
end

function RosterTracker.New(logger)
    local self = setmetatable({}, RosterTracker)
    self.logger = logger
    self.playerName = "玩家"
    self.playerClass = nil
    self.playerGuid = nil
    self.byUnit = {}      -- unitId -> memberInfo
    self.byName = {}      -- shortName -> memberInfo
    self.byGuid = {}      -- guid -> memberInfo
    self.groupType = "SOLO" -- "SOLO" | "PARTY" | "RAID"
    self.memberCount = 0
    return self
end

local function readUnitInfo(unit)
    if not (_G and _G.UnitExists and _G.UnitExists(unit)) then
        return nil
    end
    if SecretGuard.IsUnitIdentitySecret(unit) then
        return nil
    end

    local rawName = _G.UnitName and _G.UnitName(unit)
    local shortName = RosterTracker.NormalizeName(rawName)
    if not shortName then
        return nil
    end

    local guid = nil
    if _G.UnitGUID then
        local g, isSecret = SecretGuard.SafeString(_G.UnitGUID(unit), "", "unit_guid")
        if not isSecret and g ~= "" then
            guid = g
        end
    end

    local classToken = nil
    if _G.UnitClass then
        local _, token = _G.UnitClass(unit)
        local safeToken, isSecret = SecretGuard.SafeString(token, "", "unit_class")
        if not isSecret and safeToken ~= "" then
            classToken = safeToken
        end
    end

    return {
        unit       = unit,
        name       = shortName,
        guid       = guid,
        classToken = classToken,
        isPlayer   = (unit == "player"),
    }
end

-- 刷新整个队伍快照，并返回新增/离开成员差异（供记录 GROUP 事件）
function RosterTracker:Refresh()
    local prevByName = {}
    for name, info in pairs(self.byName) do
        prevByName[name] = info
    end

    -- 清空旧索引
    for k in pairs(self.byUnit) do self.byUnit[k] = nil end
    for k in pairs(self.byName) do self.byName[k] = nil end
    for k in pairs(self.byGuid) do self.byGuid[k] = nil end

    local function registerMember(info)
        if not info then return end
        self.byUnit[info.unit] = info
        self.byName[info.name] = info
        if info.guid then
            self.byGuid[info.guid] = info
        end
    end

    -- 1. 始终注册玩家本人
    local playerInfo = readUnitInfo("player")
    if playerInfo then
        self.playerName = playerInfo.name
        self.playerClass = playerInfo.classToken
        self.playerGuid = playerInfo.guid
        registerMember(playerInfo)
    end

    -- 2. 检测团队或小队
    local isRaid = _G and _G.IsInRaid and _G.IsInRaid()
    local isGroup = _G and _G.IsInGroup and _G.IsInGroup()
    local numMembers = (_G and _G.GetNumGroupMembers and _G.GetNumGroupMembers()) or 0

    if isRaid and numMembers > 0 then
        self.groupType = "RAID"
        for i = 1, numMembers do
            local unit = "raid" .. i
            local info = readUnitInfo(unit)
            if info then
                if info.name == self.playerName then
                    info.isPlayer = true
                end
                registerMember(info)
            end
        end
    elseif isGroup and numMembers > 1 then
        self.groupType = "PARTY"
        for i = 1, numMembers - 1 do
            local unit = "party" .. i
            registerMember(readUnitInfo(unit))
        end
    else
        self.groupType = "SOLO"
    end

    -- 统计数量与计算变更差异
    local count = 0
    local joined = {}
    local left = {}

    for name, info in pairs(self.byName) do
        count = count + 1
        if not prevByName[name] and not info.isPlayer then
            joined[#joined + 1] = info
        end
    end
    for name, info in pairs(prevByName) do
        if not self.byName[name] and not info.isPlayer then
            left[#left + 1] = info
        end
    end

    self.memberCount = count
    if self.logger then
        self.logger:Debug("Roster", "刷新队伍: 模式=%s, 成员数=%d, 新增=%d, 离开=%d",
            self.groupType, count, #joined, #left)
    end

    return joined, left
end

-- 判断 unitId 是否属于跟踪范围（player / partyN / raidN）
function RosterTracker:IsTrackedUnit(unit)
    if unit == nil or SecretGuard.IsSecret(unit) or type(unit) ~= "string" then
        return false
    end
    if self.byUnit[unit] then
        return true
    end
    if unit == "player" then
        return true
    end
    if string.match(unit, "^party%d+$") or string.match(unit, "^raid%d+$") then
        return true
    end
    return false
end

-- 根据 unitId 获取成员信息
function RosterTracker:GetByUnit(unit)
    if unit == nil or SecretGuard.IsSecret(unit) then return nil end
    local cached = self.byUnit[unit]
    if cached then
        return cached
    end
    if self:IsTrackedUnit(unit) then
        local info = readUnitInfo(unit)
        if info then
            self.byUnit[unit] = info
            self.byName[info.name] = info
            if info.guid then
                self.byGuid[info.guid] = info
            end
            return info
        end
    end
    return nil
end

-- 根据角色名或 GUID 判断是否属于玩家/小队/团队成员
function RosterTracker:FindMember(name, guid)
    if guid ~= nil then
        local safeGuid, isSecret = SecretGuard.SafeString(guid, "", "find_guid")
        if not isSecret and safeGuid ~= "" and self.byGuid[safeGuid] then
            return self.byGuid[safeGuid]
        end
    end
    local shortName = RosterTracker.NormalizeName(name)
    if shortName and self.byName[shortName] then
        return self.byName[shortName]
    end
    return nil
end

function RosterTracker:GetPlayerName()
    return self.playerName
end

function RosterTracker:GetPlayerClass()
    return self.playerClass
end

NS.RosterTracker = RosterTracker
return RosterTracker
