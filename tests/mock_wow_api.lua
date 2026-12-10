-- tests/mock_wow_api.lua
-- WoW Forever (1.60.1 / Interface 16001 / 现代 12.0 引擎) 运行时与 Secret Value 模拟器

local MockWoW = {}

-- 模拟 12.0 Secret Value：任何直接拼接或比较都会抛错，只能通过 issecretvalue / canaccessvalue 探测
local SECRET_MT = {
    __tostring = function() error("Attempt to convert secret value to string") end,
    __concat   = function() error("Attempt to concatenate secret value") end,
}

function MockWoW.MakeSecret(raw)
    return setmetatable({ __is_mock_secret = true, __raw = raw }, SECRET_MT)
end

-- 模拟 WoW Frame（记录已注册事件，方便验证停录时是否彻底 UnregisterEvent）
function MockWoW.NewFrame()
    local frame = {
        registered = {},
        scripts = {},
    }
    function frame:RegisterEvent(ev)
        self.registered[ev] = true
    end
    function frame:UnregisterEvent(ev)
        self.registered[ev] = nil
    end
    function frame:IsEventRegistered(ev)
        return self.registered[ev] == true
    end
    function frame:RegisteredCount()
        local n = 0
        for _ in pairs(self.registered) do n = n + 1 end
        return n
    end
    function frame:SetScript(name, fn)
        self.scripts[name] = fn
    end
    return frame
end

-- 安装全局模拟环境
function MockWoW.Install()
    local state = {
        now = 1700000000,
        units = {},          -- unitId -> { name, guid, classToken, secretIdentity }
        inGroup = false,
        inRaid = false,
        numMembers = 0,
        auras = {},          -- unitId -> { helpful = {}, harmful = {}, byId = {} }
        spells = {},         -- spellId -> name
        cleuPayload = nil,
        trade = {
            playerItems = {},
            targetItems = {},
            playerMoney = 0,
            targetMoney = 0,
        },
        mail = {
            inbox = {}, -- mailIndex -> { sender, subject, money, cod, items = { [attachIdx] = { name, itemID, count, link } } }
        },
        hooks = {},
        chatMessages = {},
    }

    _G.issecretvalue = function(v)
        return type(v) == "table" and v.__is_mock_secret == true
    end
    _G.canaccessvalue = function(v)
        return not _G.issecretvalue(v)
    end
    _G.issecrettable = function(v)
        return type(v) == "table" and v.__is_mock_secret == true
    end
    _G.canaccesstable = function(v)
        return not _G.issecrettable(v)
    end
    _G.hooksecurefunc = function(name, fn)
        local orig = _G[name]
        if type(orig) == "function" then
            _G[name] = function(...)
                local r1, r2, r3 = orig(...)
                fn(...)
                return r1, r2, r3
            end
        end
    end
    _G.C_Secrets = {
        ShouldUnitIdentityBeSecret = function(unit)
            local u = state.units[unit]
            return u and u.secretIdentity == true or false
        end,
    }

    _G.time = function() return state.now end
    _G.date = function(fmt, ts)
        ts = ts or state.now
        local s = ts % 60
        local m = math.floor(ts / 60) % 60
        local h = math.floor(ts / 3600) % 24
        return string.format("%02d:%02d:%02d", h, m, s)
    end

    _G.UnitExists = function(unit) return state.units[unit] ~= nil end
    _G.UnitName = function(unit)
        local u = state.units[unit]
        return u and u.name or nil
    end
    _G.UnitGUID = function(unit)
        local u = state.units[unit]
        return u and u.guid or nil
    end
    _G.UnitClass = function(unit)
        local u = state.units[unit]
        if not u then return nil, nil end
        return u.classToken, u.classToken
    end
    _G.IsInGroup = function() return state.inGroup end
    _G.IsInRaid = function() return state.inRaid end
    _G.GetNumGroupMembers = function() return state.numMembers end

    _G.C_UnitAuras = {
        GetAuraDataByIndex = function(unit, idx, filter)
            local ua = state.auras[unit]
            if not ua then return nil end
            local list = (filter == "HARMFUL") and ua.harmful or ua.helpful
            return list and list[idx] or nil
        end,
        GetAuraDataByAuraInstanceID = function(unit, instId)
            local ua = state.auras[unit]
            return ua and ua.byId and ua.byId[instId] or nil
        end,
    }

    _G.C_Spell = {
        GetSpellName = function(spellId)
            return state.spells[spellId]
        end,
    }

    local unpackFn = table.unpack or unpack
    _G.CombatLogGetCurrentEventInfo = function()
        if not state.cleuPayload then return nil end
        return unpackFn(state.cleuPayload)
    end

    _G.GetTradePlayerItemInfo = function(slot)
        local item = state.trade.playerItems[slot]
        if not item then return nil end
        return item.name, nil, item.qty
    end
    _G.GetTradeTargetItemInfo = function(slot)
        local item = state.trade.targetItems[slot]
        if not item then return nil end
        return item.name, nil, item.qty
    end
    _G.GetPlayerTradeMoney = function() return state.trade.playerMoney end
    _G.GetTargetTradeMoney = function() return state.trade.targetMoney end

    _G.ATTACHMENTS_MAX_RECEIVE = 16
    _G.GetInboxHeaderInfo = function(mailIndex)
        local m = state.mail.inbox[mailIndex]
        if not m then return nil end
        return nil, nil, m.sender, m.subject, m.money or 0, m.cod or 0
    end
    _G.GetInboxItem = function(mailIndex, attachIndex)
        local m = state.mail.inbox[mailIndex]
        local item = m and m.items and m.items[attachIndex]
        if not item then return nil end
        return item.name, item.itemID or 0, nil, item.count or 1
    end
    _G.GetInboxItemLink = function(mailIndex, attachIndex)
        local m = state.mail.inbox[mailIndex]
        local item = m and m.items and m.items[attachIndex]
        return item and item.link or nil
    end
    _G.TakeInboxItem = function() end
    _G.TakeInboxMoney = function() end
    _G.AutoLootMailItem = function() end

    _G.DEFAULT_CHAT_FRAME = {
        AddMessage = function(_, line)
            state.chatMessages[#state.chatMessages + 1] = line
        end,
    }

    return state
end

return MockWoW
