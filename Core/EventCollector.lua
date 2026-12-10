-- ForeverEventLog: Core/EventCollector.lua
-- 核心事件采集器：监听并标准化玩家及同小队/同团队成员的各类游戏事件
-- 支持：战斗(COMBAT)、增益(BUFF)、减益(DEBUFF)、交易(TRADE)、对话(CHAT)、队伍(GROUP)、拾取(LOOT)
-- 针对 WoW Forever (16001 / 现代 12.0 引擎)：
--   1) 全部 Aura 采集使用 C_UnitAuras + UNIT_AURA 增量 updateInfo + 轻量 auraInstanceID 缓存
--   2) 全链路接入 SecretGuard，副本锁定期间零 Lua 报错并自动降级采集
--   3) 关闭记录开关时自动注销所有采集事件，实现零后台开销

local _, NS = ...
NS = NS or {}

local Constants = NS.Constants
local SecretGuard = NS.SecretGuard
local CATEGORY = Constants.CATEGORY

local EventCollector = {}
EventCollector.__index = EventCollector

-- 需要动态开关注册的事件列表
local TRACKED_EVENTS = {
    -- 队伍
    "GROUP_ROSTER_UPDATE",
    -- 战斗（基础与降级兼容事件）
    "PLAYER_REGEN_DISABLED",
    "PLAYER_REGEN_ENABLED",
    "ENCOUNTER_START",
    "ENCOUNTER_END",
    "PLAYER_DEAD",
    "UNIT_COMBAT",
    "UNIT_SPELLCAST_SUCCEEDED",
    -- Buff / Debuff
    "UNIT_AURA",
    -- 交易状态机
    "TRADE_SHOW",
    "TRADE_PLAYER_ITEM_CHANGED",
    "TRADE_TARGET_ITEM_CHANGED",
    "TRADE_MONEY_CHANGED",
    "TRADE_ACCEPT_UPDATE",
    "TRADE_CLOSED",
    "UI_INFO_MESSAGE",
    -- 对话（玩家与小队/团队相关频道）
    "CHAT_MSG_SAY",
    "CHAT_MSG_YELL",
    "CHAT_MSG_PARTY",
    "CHAT_MSG_PARTY_LEADER",
    "CHAT_MSG_RAID",
    "CHAT_MSG_RAID_LEADER",
    "CHAT_MSG_RAID_WARNING",
    "CHAT_MSG_INSTANCE_CHAT",
    "CHAT_MSG_INSTANCE_CHAT_LEADER",
    "CHAT_MSG_WHISPER",
    "CHAT_MSG_WHISPER_INFORM",
    "CHAT_MSG_EMOTE",
    -- 拾取与邮箱领取
    "CHAT_MSG_LOOT",
    "MAIL_SHOW",
    "MAIL_CLOSED",
    "MAIL_INBOX_UPDATE",
    "MAIL_SUCCESS",
    "UI_ERROR_MESSAGE",
}

local CHAT_CHANNEL_LABELS = {
    CHAT_MSG_SAY                   = "说",
    CHAT_MSG_YELL                  = "喊",
    CHAT_MSG_PARTY                 = "小队",
    CHAT_MSG_PARTY_LEADER          = "队长",
    CHAT_MSG_RAID                  = "团队",
    CHAT_MSG_RAID_LEADER           = "团长",
    CHAT_MSG_RAID_WARNING          = "团队警报",
    CHAT_MSG_INSTANCE_CHAT         = "副本",
    CHAT_MSG_INSTANCE_CHAT_LEADER  = "副本队长",
    CHAT_MSG_WHISPER               = "密语(收)",
    CHAT_MSG_WHISPER_INFORM        = "密语(发)",
    CHAT_MSG_EMOTE                 = "表情",
}

-- 将铜币格式化为 金/银/铜
local function formatMoney(copper)
    copper = tonumber(copper) or 0
    if copper <= 0 then
        return "0铜"
    end
    local g = math.floor(copper / 10000)
    local s = math.floor((copper % 10000) / 100)
    local c = copper % 100
    local parts = {}
    if g > 0 then parts[#parts + 1] = g .. "金" end
    if s > 0 then parts[#parts + 1] = s .. "银" end
    if c > 0 then parts[#parts + 1] = c .. "铜" end
    return table.concat(parts, "")
end

function EventCollector.New(opts)
    local self = setmetatable({}, EventCollector)
    self.ringBuffer = opts.ringBuffer
    self.roster     = opts.roster
    self.logger     = opts.logger
    self.onRecord   = opts.onRecord -- 新记录回调（用于标记 UI dirty）
    self.frame      = opts.frame    -- 可注入 MockFrame 用于单测
    self.enabled    = false
    self.cleuRegistered = false

    self.timeProvider = opts.timeProvider or function()
        return (_G and _G.time and _G.time()) or (os and os.time and os.time()) or 0
    end
    self.dateProvider = opts.dateProvider or function(fmt, ts)
        return (_G and _G.date and _G.date(fmt, ts)) or (os and os.date and os.date(fmt, ts)) or "00:00:00"
    end

    -- 轻量 Aura 缓存：auraCache[unit][auraInstanceID] = { name, isHarmful, stacks }
    self._auraCache = {}

    -- 交易状态机上下文
    self._tradeState = {
        active       = false,
        targetName   = "",
        playerMoney  = 0,
        targetMoney  = 0,
        playerItems  = {},
        targetItems  = {},
        playerAccept = 0,
        targetAccept = 0,
    }

    -- 邮箱领取状态与待确认队列
    self._mailOpen = false
    self._mailHooksInstalled = false
    self._pendingMailTakes = {}

    -- 采集统计
    self.stats = {
        eventsReceived = 0,
        recordsWritten = 0,
        errorsCaught   = 0,
        byCategory     = {},
    }

    return self
end

function EventCollector:IsEnabled()
    return self.enabled
end

-- 内部写入统一入口
function EventCollector:Record(category, subType, actor, actorClass, actorGuid, target, summary, detail)
    local ts = self.timeProvider()
    local timeStr = self.dateProvider("%H:%M:%S", ts)

    local rec = self.ringBuffer:Push({
        ts         = ts,
        timeStr    = timeStr,
        category   = category,
        subType    = subType or "",
        actor      = actor or self.roster:GetPlayerName() or "玩家",
        actorClass = actorClass,
        actorGuid  = actorGuid,
        target     = target or "",
        summary    = summary or "",
        detail     = detail or "",
    })

    self.stats.recordsWritten = self.stats.recordsWritten + 1
    self.stats.byCategory[category] = (self.stats.byCategory[category] or 0) + 1

    if self.onRecord then
        pcall(self.onRecord, rec)
    end
    return rec
end

-- 开启或关闭记录（关闭时主动注销所有事件监听以节省 CPU 和内存）
function EventCollector:SetEnabled(flag)
    local nextState = flag and true or false
    if self.enabled == nextState then
        return self.enabled
    end
    self.enabled = nextState

    if self.frame then
        if nextState then
            for i = 1, #TRACKED_EVENTS do
                local ev = TRACKED_EVENTS[i]
                local ok, err = pcall(self.frame.RegisterEvent, self.frame, ev)
                if not ok and self.logger then
                    self.logger:Warn("Collector", "注册事件 %s 失败: %s", ev, tostring(err))
                end
            end
            -- 尝试防御性注册 COMBAT_LOG_EVENT_UNFILTERED（12.0/无限服可能受限或不可用）
            local okCleu = pcall(self.frame.RegisterEvent, self.frame, "COMBAT_LOG_EVENT_UNFILTERED")
            self.cleuRegistered = okCleu and true or false
            if self.logger then
                self.logger:Info("Collector", "已开启事件记录 (CLEU注册=%s)", tostring(self.cleuRegistered))
            end
            -- 安装邮箱安全后置钩子（仅安装一次，停录时通过 self.enabled 零开销短路）
            self:InstallMailHooks()
            -- 刷新一次队伍与玩家初始 Aura 缓存
            self.roster:Refresh()
            self:SnapshotUnitAuras("player")
        else
            for i = 1, #TRACKED_EVENTS do
                pcall(self.frame.UnregisterEvent, self.frame, TRACKED_EVENTS[i])
            end
            if self.cleuRegistered then
                pcall(self.frame.UnregisterEvent, self.frame, "COMBAT_LOG_EVENT_UNFILTERED")
                self.cleuRegistered = false
            end
            -- 释放 Aura 缓存与邮箱待确认队列，减少停录内存占用
            self:ClearAuraCache()
            self:ClearPendingMailTakes()
            self._mailOpen = false
            if self.logger then
                self.logger:Info("Collector", "已停止事件记录，并注销所有高频事件监听")
            end
        end
    end

    return self.enabled
end

function EventCollector:ClearAuraCache()
    for u in pairs(self._auraCache) do
        self._auraCache[u] = nil
    end
end

-- 为单个单位建立 Aura 初始快照（使用现代 C_UnitAuras）
function EventCollector:SnapshotUnitAuras(unit)
    local cAuras = _G and _G.C_UnitAuras
    if type(cAuras) ~= "table" or type(cAuras.GetAuraDataByIndex) ~= "function" then
        return
    end
    local unitMap = {}
    self._auraCache[unit] = unitMap

    local filters = { "HELPFUL", "HARMFUL" }
    for f = 1, 2 do
        local filter = filters[f]
        local isHarmful = (filter == "HARMFUL")
        for idx = 1, 40 do
            local ok, aura = pcall(cAuras.GetAuraDataByIndex, unit, idx, filter)
            if not ok or aura == nil then
                break
            end
            if not SecretGuard.IsSecret(aura) and type(aura) == "table" then
                local instId, idSecret = SecretGuard.SafeNumber(aura.auraInstanceID, 0, "aura_id")
                local name, nameSecret = SecretGuard.SafeString(aura.name, "", "aura_name")
                if not idSecret and instId > 0 and not nameSecret and name ~= "" then
                    local stacks = SecretGuard.SafeNumber(aura.applications, 0, "aura_stacks")
                    unitMap[instId] = {
                        name      = name,
                        isHarmful = isHarmful,
                        stacks    = stacks,
                    }
                end
            end
        end
    end
end

-- ================== 各类事件处理器 ==================

function EventCollector:HandleGroupRosterUpdate()
    local joined, left = self.roster:Refresh()
    for i = 1, #joined do
        local m = joined[i]
        self:Record(CATEGORY.GROUP, "JOIN", m.name, m.classToken, m.guid, "",
            "加入队伍/团队", "当前模式: " .. self.roster.groupType)
    end
    for i = 1, #left do
        local m = left[i]
        self:Record(CATEGORY.GROUP, "LEAVE", m.name, m.classToken, m.guid, "",
            "离开队伍/团队", "当前模式: " .. self.roster.groupType)
    end
end

function EventCollector:HandleCombatState(inCombat)
    local pName = self.roster:GetPlayerName()
    local pClass = self.roster:GetPlayerClass()
    if inCombat then
        self:Record(CATEGORY.COMBAT, "ENTER_COMBAT", pName, pClass, self.roster.playerGuid, "",
            "进入战斗", "状态切换")
    else
        self:Record(CATEGORY.COMBAT, "LEAVE_COMBAT", pName, pClass, self.roster.playerGuid, "",
            "离开战斗", "状态切换")
    end
end

function EventCollector:HandleEncounter(isStart, encounterId, encounterName)
    local name = SecretGuard.SafeString(encounterName, "未知首领", "encounter_name")
    local pName = self.roster:GetPlayerName()
    local pClass = self.roster:GetPlayerClass()
    if isStart then
        self:Record(CATEGORY.COMBAT, "ENCOUNTER_START", pName, pClass, self.roster.playerGuid, name,
            "首领战开始: " .. name, "EncounterID=" .. tostring(encounterId or ""))
    else
        self:Record(CATEGORY.COMBAT, "ENCOUNTER_END", pName, pClass, self.roster.playerGuid, name,
            "首领战结束: " .. name, "EncounterID=" .. tostring(encounterId or ""))
    end
end

function EventCollector:HandlePlayerDead()
    self:Record(CATEGORY.COMBAT, "DEATH", self.roster:GetPlayerName(), self.roster:GetPlayerClass(),
        self.roster.playerGuid, "", "角色阵亡", "")
end

function EventCollector:HandleUnitCombat(unit, action, descriptor, amount, damageType)
    if not self.roster:IsTrackedUnit(unit) then
        return
    end
    local member = self.roster:GetByUnit(unit)
    if not member then
        return
    end
    local safeAction, aSecret = SecretGuard.SafeString(action, "", "unit_combat_action")
    if aSecret or safeAction == "" then
        return
    end
    local safeAmount, amtSecret = SecretGuard.SafeNumber(amount, 0, "unit_combat_amount")
    local safeDesc = SecretGuard.SafeString(descriptor, "", "unit_combat_desc")
    local amountText = amtSecret and "[受限数值]" or tostring(safeAmount)
    local summary
    if safeAction == "HEAL" then
        summary = "受到治疗 +" .. amountText
    elseif safeAction == "WOUND" then
        summary = "受到伤害 -" .. amountText
    else
        summary = safeAction .. " " .. amountText
    end
    if safeDesc ~= "" then
        summary = summary .. " (" .. safeDesc .. ")"
    end
    self:Record(CATEGORY.COMBAT, safeAction, member.name, member.classToken, member.guid, "",
        summary, "UNIT_COMBAT")
end

function EventCollector:HandleUnitSpellcastSucceeded(unit, castGUID, spellId)
    if not self.roster:IsTrackedUnit(unit) then
        return
    end
    local member = self.roster:GetByUnit(unit)
    if not member then
        return
    end
    local safeSpellId, isSecret = SecretGuard.SafeNumber(spellId, 0, "spell_id")
    if isSecret or safeSpellId == 0 then
        return
    end
    local spellName = nil
    if _G and _G.C_Spell and _G.C_Spell.GetSpellName then
        local ok, n = pcall(_G.C_Spell.GetSpellName, safeSpellId)
        if ok then
            spellName = SecretGuard.SafeString(n, "", "spell_name")
        end
    elseif _G and _G.GetSpellInfo then
        local ok, n = pcall(_G.GetSpellInfo, safeSpellId)
        if ok then
            spellName = SecretGuard.SafeString(n, "", "spell_name")
        end
    end
    if not spellName or spellName == "" then
        spellName = "法术#" .. tostring(safeSpellId)
    end
    self:Record(CATEGORY.COMBAT, "CAST", member.name, member.classToken, member.guid, "",
        "施放 " .. spellName, "SpellID=" .. tostring(safeSpellId))
end

-- 防御性处理 COMBAT_LOG_EVENT_UNFILTERED（在无限服非锁定场景提供更丰富战斗信息）
function EventCollector:HandleCombatLogEvent()
    if not (_G and type(_G.CombatLogGetCurrentEventInfo) == "function") then
        return
    end
    local ok, _, subEvent, _, srcGuid, srcName, _, _, dstGuid, dstName, _, _, arg12, arg13, arg14, arg15 =
        pcall(_G.CombatLogGetCurrentEventInfo)
    if not ok or subEvent == nil then
        return
    end

    local safeSub, subSecret = SecretGuard.SafeString(subEvent, "", "cleu_sub")
    if subSecret or safeSub == "" then
        return
    end

    -- 仅关心伤害、治疗、击杀/死亡等关键战斗子事件（Aura 已由 UNIT_AURA 精确追踪，避免重复）
    local interested = (
        safeSub == "SWING_DAMAGE" or safeSub == "SPELL_DAMAGE" or safeSub == "RANGE_DAMAGE" or
        safeSub == "SPELL_PERIODIC_DAMAGE" or safeSub == "SPELL_HEAL" or
        safeSub == "SPELL_PERIODIC_HEAL" or safeSub == "UNIT_DIED" or safeSub == "PARTY_KILL"
    )
    if not interested then
        return
    end

    local srcMember = self.roster:FindMember(srcName, srcGuid)
    local dstMember = self.roster:FindMember(dstName, dstGuid)
    if not srcMember and not dstMember then
        return
    end

    local actorMember = srcMember or dstMember
    local safeDst = SecretGuard.SafeString(dstName, "未知目标", "cleu_dst")
    local safeSrc = SecretGuard.SafeString(srcName, "未知来源", "cleu_src")
    local summary

    if safeSub == "UNIT_DIED" then
        summary = "阵亡"
    elseif safeSub == "PARTY_KILL" then
        summary = "击杀 " .. safeDst
    elseif safeSub == "SWING_DAMAGE" then
        local dmg, sec = SecretGuard.SafeNumber(arg12, 0, "cleu_dmg")
        local amt = sec and "[受限]" or tostring(dmg)
        summary = string.format("近战攻击 %s 造成 %s 伤害", safeDst, amt)
    elseif safeSub == "SPELL_HEAL" or safeSub == "SPELL_PERIODIC_HEAL" then
        local sp = SecretGuard.SafeString(arg13, "治疗", "cleu_spell")
        local heal, sec = SecretGuard.SafeNumber(arg15, 0, "cleu_heal")
        local amt = sec and "[受限]" or tostring(heal)
        summary = string.format("%s 治疗 %s +%s", sp, safeDst, amt)
    else
        local sp = SecretGuard.SafeString(arg13, "法术", "cleu_spell")
        local dmg, sec = SecretGuard.SafeNumber(arg15, 0, "cleu_dmg")
        local amt = sec and "[受限]" or tostring(dmg)
        summary = string.format("%s 命中 %s 造成 %s 伤害", sp, safeDst, amt)
    end

    self:Record(CATEGORY.COMBAT, safeSub, actorMember.name, actorMember.classToken, actorMember.guid,
        safeDst, summary, safeSrc .. " -> " .. safeDst)
end

-- 现代 12.0 / WoW Forever UNIT_AURA 增量追踪
function EventCollector:HandleUnitAura(unit, updateInfo)
    if not self.roster:IsTrackedUnit(unit) then
        return
    end
    local member = self.roster:GetByUnit(unit)
    if not member then
        return
    end

    local unitMap = self._auraCache[unit]
    if not unitMap then
        unitMap = {}
        self._auraCache[unit] = unitMap
    end

    if SecretGuard.IsSecret(updateInfo) or type(updateInfo) ~= "table" then
        self:SnapshotUnitAuras(unit)
        return
    end

    -- WoW 12.0+ updateInfo.isFullUpdate 可能是 Secret Boolean，禁止直接执行 if 布尔测试
    local isFullUpdate = SecretGuard.SafeBool(updateInfo.isFullUpdate, true, "aura_full_update")
    if isFullUpdate then
        self:SnapshotUnitAuras(unit)
        return
    end

    -- 1. 新增 Buff / Debuff
    local addedAuras = SecretGuard.SafeTable(updateInfo.addedAuras, "aura_added")
    if addedAuras then
        for i = 1, #addedAuras do
            local aura = addedAuras[i]
            if not SecretGuard.IsSecret(aura) and type(aura) == "table" then
                local instId, idSec = SecretGuard.SafeNumber(aura.auraInstanceID, 0, "aura_add_id")
                local name, nameSec = SecretGuard.SafeString(aura.name, "", "aura_add_name")
                local isHarmful = SecretGuard.SafeBool(aura.isHarmful, false, "aura_add_harm")
                local stacks = SecretGuard.SafeNumber(aura.applications, 0, "aura_add_stacks")
                if not nameSec and name ~= "" then
                    if not idSec and instId > 0 then
                        unitMap[instId] = { name = name, isHarmful = isHarmful, stacks = stacks }
                    end
                    local cat = isHarmful and CATEGORY.DEBUFF or CATEGORY.BUFF
                    local tag = isHarmful and "获得减益: " or "获得增益: "
                    local stackText = (stacks > 1) and (" x" .. stacks) or ""
                    self:Record(cat, "AURA_GAIN", member.name, member.classToken, member.guid, "",
                        tag .. name .. stackText, unit)
                end
            end
        end
    end

    -- 2. 更新层数（仅当层数变化时记录，避免刷屏）
    local cAuras = _G and _G.C_UnitAuras
    local updatedIds = SecretGuard.SafeTable(updateInfo.updatedAuraInstanceIDs, "aura_updated")
    if updatedIds and cAuras and cAuras.GetAuraDataByAuraInstanceID then
        for i = 1, #updatedIds do
            local instId, idSec = SecretGuard.SafeNumber(updatedIds[i], 0, "aura_upd_id")
            if not idSec and instId > 0 then
                local ok, aura = pcall(cAuras.GetAuraDataByAuraInstanceID, unit, instId)
                if ok and not SecretGuard.IsSecret(aura) and type(aura) == "table" then
                    local name, nameSec = SecretGuard.SafeString(aura.name, "", "aura_upd_name")
                    local stacks = SecretGuard.SafeNumber(aura.applications, 0, "aura_upd_stacks")
                    local isHarmful = SecretGuard.SafeBool(aura.isHarmful, false, "aura_upd_harm")
                    local prev = unitMap[instId]
                    if not nameSec and name ~= "" and prev and prev.stacks ~= stacks and stacks > 0 then
                        prev.stacks = stacks
                        local cat = isHarmful and CATEGORY.DEBUFF or CATEGORY.BUFF
                        self:Record(cat, "AURA_STACK", member.name, member.classToken, member.guid, "",
                            string.format("%s 层数变更: x%d", name, stacks), unit)
                    end
                end
            end
        end
    end

    -- 3. 消失的 Buff / Debuff（从轻量缓存反查名称）
    local removedIds = SecretGuard.SafeTable(updateInfo.removedAuraInstanceIDs, "aura_removed")
    if removedIds then
        for i = 1, #removedIds do
            local instId, idSec = SecretGuard.SafeNumber(removedIds[i], 0, "aura_rem_id")
            if not idSec and instId > 0 then
                local prev = unitMap[instId]
                if prev then
                    unitMap[instId] = nil
                    local cat = prev.isHarmful and CATEGORY.DEBUFF or CATEGORY.BUFF
                    local tag = prev.isHarmful and "减益消失: " or "增益消失: "
                    self:Record(cat, "AURA_FADE", member.name, member.classToken, member.guid, "",
                        tag .. prev.name, unit)
                end
            end
        end
    end
end

-- ================== 交易状态机 ==================

function EventCollector:ResetTradeState()
    local ts = self._tradeState
    ts.active = false
    ts.targetName = ""
    ts.playerMoney = 0
    ts.targetMoney = 0
    ts.playerAccept = 0
    ts.targetAccept = 0
    for k in pairs(ts.playerItems) do ts.playerItems[k] = nil end
    for k in pairs(ts.targetItems) do ts.targetItems[k] = nil end
end

function EventCollector:HandleTradeShow()
    self:ResetTradeState()
    local ts = self._tradeState
    ts.active = true
    local rawTarget = (_G and _G.UnitName and _G.UnitName("NPC")) or "交易对象"
    ts.targetName = NS.RosterTracker.NormalizeName(rawTarget) or "交易对象"
    self:Record(CATEGORY.TRADE, "TRADE_OPEN", self.roster:GetPlayerName(), self.roster:GetPlayerClass(),
        self.roster.playerGuid, ts.targetName, "开启交易 -> " .. ts.targetName, "")
end

function EventCollector:HandleTradeItemChanged(isPlayer, slotIndex)
    local ts = self._tradeState
    if not ts.active then return end
    local name, _, quantity
    if isPlayer and _G and _G.GetTradePlayerItemInfo then
        name, _, quantity = _G.GetTradePlayerItemInfo(slotIndex)
    elseif (not isPlayer) and _G and _G.GetTradeTargetItemInfo then
        name, _, quantity = _G.GetTradeTargetItemInfo(slotIndex)
    end
    local safeName = SecretGuard.SafeString(name, "", "trade_item")
    local qty = SecretGuard.SafeNumber(quantity, 1, "trade_qty")
    local list = isPlayer and ts.playerItems or ts.targetItems

    if safeName ~= "" then
        list[slotIndex] = safeName .. (qty > 1 and (" x" .. qty) or "")
        local who = isPlayer and "我方放入: " or (ts.targetName .. " 放入: ")
        self:Record(CATEGORY.TRADE, "TRADE_ITEM", self.roster:GetPlayerName(), self.roster:GetPlayerClass(),
            self.roster.playerGuid, ts.targetName, who .. list[slotIndex], "槽位#" .. tostring(slotIndex))
    else
        list[slotIndex] = nil
    end
end

function EventCollector:HandleTradeMoneyChanged()
    local ts = self._tradeState
    if not ts.active then return end
    local pMoney = (_G and _G.GetPlayerTradeMoney and _G.GetPlayerTradeMoney()) or 0
    local tMoney = (_G and _G.GetTargetTradeMoney and _G.GetTargetTradeMoney()) or 0
    pMoney = SecretGuard.SafeNumber(pMoney, 0, "trade_pmoney")
    tMoney = SecretGuard.SafeNumber(tMoney, 0, "trade_tmoney")
    if pMoney ~= ts.playerMoney or tMoney ~= ts.targetMoney then
        ts.playerMoney = pMoney
        ts.targetMoney = tMoney
        self:Record(CATEGORY.TRADE, "TRADE_MONEY", self.roster:GetPlayerName(), self.roster:GetPlayerClass(),
            self.roster.playerGuid, ts.targetName,
            string.format("交易金币更新: 我方 %s / 对方 %s", formatMoney(pMoney), formatMoney(tMoney)), "")
    end
end

function EventCollector:HandleTradeAcceptUpdate(playerAccepted, targetAccepted)
    local ts = self._tradeState
    if not ts.active then return end
    ts.playerAccept = tonumber(playerAccepted) or 0
    ts.targetAccept = tonumber(targetAccepted) or 0
    if ts.playerAccept == 1 and ts.targetAccept == 1 then
        self:Record(CATEGORY.TRADE, "TRADE_CONFIRM", self.roster:GetPlayerName(), self.roster:GetPlayerClass(),
            self.roster.playerGuid, ts.targetName, "双方已确认交易 (" .. ts.targetName .. ")", "")
    end
end

function EventCollector:HandleTradeClosed()
    local ts = self._tradeState
    if not ts.active then return end
    local summary = string.format("交易窗口关闭 (%s) | 金币: 我方 %s / 对方 %s",
        ts.targetName, formatMoney(ts.playerMoney), formatMoney(ts.targetMoney))
    self:Record(CATEGORY.TRADE, "TRADE_CLOSE", self.roster:GetPlayerName(), self.roster:GetPlayerClass(),
        self.roster.playerGuid, ts.targetName, summary, "")
    self:ResetTradeState()
end

function EventCollector:HandleUIInfoMessage(msgType, message)
    local safeMsg, isSec = SecretGuard.SafeString(message, "", "ui_info")
    if isSec or safeMsg == "" then return end
    -- 捕获交易完成提示（中英文兼容）
    if string.find(safeMsg, "交易完成", 1, true) or string.find(safeMsg, "Trade complete", 1, true) then
        self:Record(CATEGORY.TRADE, "TRADE_COMPLETE", self.roster:GetPlayerName(), self.roster:GetPlayerClass(),
            self.roster.playerGuid, self._tradeState.targetName, safeMsg, "")
    end
end

-- ================== 对话与拾取 ==================

function EventCollector:HandleChatMessage(event, text, sender, _, _, _, _, _, _, _, _, _, guid)
    local safeText, tSec = SecretGuard.SafeString(text, "", "chat_text")
    local safeSender, sSec = SecretGuard.SafeString(sender, "", "chat_sender")
    if tSec or sSec or safeText == "" then
        return
    end

    local channelLabel = CHAT_CHANNEL_LABELS[event] or "对话"
    local actorName, actorClass, actorGuid

    if event == "CHAT_MSG_WHISPER_INFORM" then
        -- 玩家发出的密语
        actorName = self.roster:GetPlayerName()
        actorClass = self.roster:GetPlayerClass()
        actorGuid = self.roster.playerGuid
        local targetShort = NS.RosterTracker.NormalizeName(safeSender) or safeSender
        self:Record(CATEGORY.CHAT, channelLabel, actorName, actorClass, actorGuid, targetShort,
            string.format("[%s -> %s] %s", channelLabel, targetShort, safeText), event)
        return
    elseif event == "CHAT_MSG_WHISPER" then
        -- 玩家收到的密语（即使对方不在队伍也与使用者角色直接相关）
        local member = self.roster:FindMember(safeSender, guid)
        actorName = (member and member.name) or NS.RosterTracker.NormalizeName(safeSender) or safeSender
        actorClass = member and member.classToken
        actorGuid = member and member.guid
        self:Record(CATEGORY.CHAT, channelLabel, actorName, actorClass, actorGuid, self.roster:GetPlayerName(),
            string.format("[%s] %s", channelLabel, safeText), event)
        return
    end

    -- 其他频道仅记录玩家本人及当前小队/团队成员发言
    local member = self.roster:FindMember(safeSender, guid)
    if not member then
        return
    end

    self:Record(CATEGORY.CHAT, channelLabel, member.name, member.classToken, member.guid, "",
        string.format("[%s] %s", channelLabel, safeText), event)
end

function EventCollector:HandleLootMessage(text)
    local safeText, isSec = SecretGuard.SafeString(text, "", "loot_text")
    if isSec or safeText == "" then return end

    -- 尝试匹配队伍成员或“你获得了”
    local actorName = self.roster:GetPlayerName()
    local actorClass = self.roster:GetPlayerClass()
    local actorGuid = self.roster.playerGuid
    local matched = string.find(safeText, "你获得了", 1, true)
        or string.find(safeText, "你收到了", 1, true)
        or string.find(safeText, "You receive loot", 1, true)
        or string.find(safeText, "You receive item", 1, true)

    if not matched then
        for name, info in pairs(self.roster.byName) do
            if string.find(safeText, name, 1, true) then
                actorName = info.name
                actorClass = info.classToken
                actorGuid = info.guid
                matched = true
                break
            end
        end
    end

    if matched then
        self:Record(CATEGORY.LOOT, "LOOT", actorName, actorClass, actorGuid, "", safeText, "")
    end
end

-- ================== 邮箱物品与金币领取追踪 ==================

function EventCollector:ClearPendingMailTakes()
    local q = self._pendingMailTakes
    for i = #q, 1, -1 do
        q[i] = nil
    end
end

function EventCollector:QueuePendingMailTake(entry)
    local q = self._pendingMailTakes
    for i = 1, #q do
        local ex = q[i]
        if ex.kind == entry.kind and ex.mailIndex == entry.mailIndex and ex.attachIndex == entry.attachIndex then
            return
        end
    end
    q[#q + 1] = entry
end

function EventCollector:InstallMailHooks()
    if self._mailHooksInstalled then
        return
    end
    local hookFn = _G and _G.hooksecurefunc
    if type(hookFn) ~= "function" then
        return
    end
    self._mailHooksInstalled = true

    if type(_G.TakeInboxItem) == "function" then
        pcall(hookFn, "TakeInboxItem", function(mailIndex, attachIndex)
            if self.enabled then
                pcall(self.OnTakeInboxItem, self, mailIndex, attachIndex)
            end
        end)
    end
    if type(_G.TakeInboxMoney) == "function" then
        pcall(hookFn, "TakeInboxMoney", function(mailIndex)
            if self.enabled then
                pcall(self.OnTakeInboxMoney, self, mailIndex)
            end
        end)
    end
    if type(_G.AutoLootMailItem) == "function" then
        pcall(hookFn, "AutoLootMailItem", function(mailIndex)
            if self.enabled then
                pcall(self.OnAutoLootMailItem, self, mailIndex)
            end
        end)
    end
end

function EventCollector:ReadMailHeader(mailIndex)
    if not (_G and type(_G.GetInboxHeaderInfo) == "function") then
        return "未知寄件人", "", 0, 0
    end
    local ok, _, _, rawSender, rawSubject, rawMoney, rawCod = pcall(_G.GetInboxHeaderInfo, mailIndex)
    if not ok then
        return "未知寄件人", "", 0, 0
    end
    local sender = NS.RosterTracker.NormalizeName(rawSender) or "未知寄件人"
    local subject = SecretGuard.SafeString(rawSubject, "", "mail_subject")
    local money = SecretGuard.SafeNumber(rawMoney, 0, "mail_money")
    local cod = SecretGuard.SafeNumber(rawCod, 0, "mail_cod")
    return sender, subject, money, cod
end

function EventCollector:OnTakeInboxItem(mailIndex, attachIndex)
    if not (_G and type(_G.GetInboxItem) == "function") then
        return
    end
    local mIdx = SecretGuard.SafeNumber(mailIndex, 0, "mail_idx")
    local aIdx = SecretGuard.SafeNumber(attachIndex, 0, "mail_attach_idx")
    if mIdx <= 0 or aIdx <= 0 then
        return
    end

    local ok, rawName, _, _, rawCount = pcall(_G.GetInboxItem, mIdx, aIdx)
    if not ok then
        return
    end
    local itemName = SecretGuard.SafeString(rawName, "", "mail_item_name")
    local itemLink = ""
    if type(_G.GetInboxItemLink) == "function" then
        local okLink, rawLink = pcall(_G.GetInboxItemLink, mIdx, aIdx)
        if okLink then
            itemLink = SecretGuard.SafeString(rawLink, "", "mail_item_link")
        end
    end
    if itemLink == "" and itemName == "" then
        return
    end

    local count = SecretGuard.SafeNumber(rawCount, 1, "mail_item_count")
    if count < 1 then count = 1 end
    local sender, subject = self:ReadMailHeader(mIdx)
    local itemText = (itemLink ~= "" and itemLink) or ("[" .. itemName .. "]")

    self:QueuePendingMailTake({
        kind        = "ITEM",
        mailIndex   = mIdx,
        attachIndex = aIdx,
        sender      = sender,
        subject     = subject,
        itemText    = itemText,
        count       = count,
    })
end

function EventCollector:OnTakeInboxMoney(mailIndex)
    local mIdx = SecretGuard.SafeNumber(mailIndex, 0, "mail_idx")
    if mIdx <= 0 then
        return
    end
    local sender, subject, money = self:ReadMailHeader(mIdx)
    if money <= 0 then
        return
    end
    self:QueuePendingMailTake({
        kind        = "MONEY",
        mailIndex   = mIdx,
        attachIndex = 0,
        sender      = sender,
        subject     = subject,
        money       = money,
    })
end

function EventCollector:OnAutoLootMailItem(mailIndex)
    local mIdx = SecretGuard.SafeNumber(mailIndex, 0, "mail_idx")
    if mIdx <= 0 then
        return
    end
    local _, _, money, cod = self:ReadMailHeader(mIdx)
    if cod > 0 then
        -- 付费取信不会由 AutoLootMailItem 自动领取
        return
    end
    if money > 0 then
        self:OnTakeInboxMoney(mIdx)
    end
    local maxAttach = (_G and tonumber(_G.ATTACHMENTS_MAX_RECEIVE)) or 16
    if _G and type(_G.GetInboxItem) == "function" then
        for j = 1, maxAttach do
            local ok, rawName = pcall(_G.GetInboxItem, mIdx, j)
            if ok and rawName ~= nil and not SecretGuard.IsSecret(rawName) and rawName ~= "" then
                self:OnTakeInboxItem(mIdx, j)
            end
        end
    end
end

function EventCollector:FlushPendingMailTakes()
    local q = self._pendingMailTakes
    local count = #q
    if count == 0 then
        return
    end
    local snapshot = {}
    for i = 1, count do
        snapshot[i] = q[i]
        q[i] = nil
    end

    local pName = self.roster:GetPlayerName()
    local pClass = self.roster:GetPlayerClass()
    local pGuid = self.roster.playerGuid

    for i = 1, count do
        local entry = snapshot[i]
        local detail = (entry.subject and entry.subject ~= "") and ("主题: " .. entry.subject) or "邮箱领取"
        if entry.kind == "ITEM" then
            local qtyText = (entry.count and entry.count > 1) and (" x" .. entry.count) or ""
            local summary = string.format("邮件获得: %s%s (来自 %s)", entry.itemText, qtyText, entry.sender)
            self:Record(CATEGORY.LOOT, "MAIL_ITEM", pName, pClass, pGuid, entry.sender, summary, detail)
        elseif entry.kind == "MONEY" then
            local summary = string.format("邮件收取金币: %s (来自 %s)", formatMoney(entry.money), entry.sender)
            self:Record(CATEGORY.LOOT, "MAIL_MONEY", pName, pClass, pGuid, entry.sender, summary, detail)
        end
    end
end

function EventCollector:HandleMailShow()
    self._mailOpen = true
    self:ClearPendingMailTakes()
end

function EventCollector:HandleMailClosed()
    self._mailOpen = false
    self:ClearPendingMailTakes()
end

function EventCollector:HandleUIErrorMessage()
    if self._mailOpen and #self._pendingMailTakes > 0 then
        self:ClearPendingMailTakes()
    end
end

-- ================== 统一事件分发入口（带 pcall 容错与日志记录） ==================

function EventCollector:Dispatch(event, ...)
    if not self.enabled then
        return
    end
    self.stats.eventsReceived = self.stats.eventsReceived + 1

    local ok, err = pcall(self._dispatchInternal, self, event, ...)
    if not ok then
        self.stats.errorsCaught = self.stats.errorsCaught + 1
        if self.logger then
            self.logger:Error("Collector", "处理事件 %s 发生异常: %s", tostring(event), tostring(err))
        end
    end
end

function EventCollector:_dispatchInternal(event, ...)
    if event == "GROUP_ROSTER_UPDATE" then
        self:HandleGroupRosterUpdate()
    elseif event == "PLAYER_REGEN_DISABLED" then
        self:HandleCombatState(true)
    elseif event == "PLAYER_REGEN_ENABLED" then
        self:HandleCombatState(false)
    elseif event == "ENCOUNTER_START" then
        self:HandleEncounter(true, ...)
    elseif event == "ENCOUNTER_END" then
        self:HandleEncounter(false, ...)
    elseif event == "PLAYER_DEAD" then
        self:HandlePlayerDead()
    elseif event == "UNIT_COMBAT" then
        self:HandleUnitCombat(...)
    elseif event == "UNIT_SPELLCAST_SUCCEEDED" then
        self:HandleUnitSpellcastSucceeded(...)
    elseif event == "COMBAT_LOG_EVENT_UNFILTERED" then
        self:HandleCombatLogEvent()
    elseif event == "UNIT_AURA" then
        self:HandleUnitAura(...)
    elseif event == "TRADE_SHOW" then
        self:HandleTradeShow()
    elseif event == "TRADE_PLAYER_ITEM_CHANGED" then
        self:HandleTradeItemChanged(true, ...)
    elseif event == "TRADE_TARGET_ITEM_CHANGED" then
        self:HandleTradeItemChanged(false, ...)
    elseif event == "TRADE_MONEY_CHANGED" then
        self:HandleTradeMoneyChanged()
    elseif event == "TRADE_ACCEPT_UPDATE" then
        self:HandleTradeAcceptUpdate(...)
    elseif event == "TRADE_CLOSED" then
        self:HandleTradeClosed()
    elseif event == "UI_INFO_MESSAGE" then
        self:HandleUIInfoMessage(...)
    elseif event == "CHAT_MSG_LOOT" then
        self:HandleLootMessage(...)
    elseif event == "MAIL_SHOW" then
        self:HandleMailShow()
    elseif event == "MAIL_CLOSED" then
        self:HandleMailClosed()
    elseif event == "MAIL_INBOX_UPDATE" or event == "MAIL_SUCCESS" then
        self:FlushPendingMailTakes()
    elseif event == "UI_ERROR_MESSAGE" then
        self:HandleUIErrorMessage(...)
    elseif CHAT_CHANNEL_LABELS[event] then
        self:HandleChatMessage(event, ...)
    end
end

NS.EventCollector = EventCollector
return EventCollector
