-- tests/test_event_collector.lua
return function(T, NS, MockWoW)
    local function createHarness()
        local state = MockWoW.Install()
        state.units["player"] = { name = "主角法师", guid = "P-1", classToken = "MAGE" }
        state.units["party1"] = { name = "队友牧师", guid = "P-2", classToken = "PRIEST" }
        state.inGroup = true
        state.numMembers = 2
        state.spells[133] = "火球术"

        local logger = NS.Logger.New({ level = NS.Constants.LOG_LEVEL.DEBUG, logToChat = false })
        local rb     = NS.RingBuffer.New(100)
        local roster = NS.RosterTracker.New(logger)
        local frame  = MockWoW.NewFrame()
        local col    = NS.EventCollector.New({
            ringBuffer = rb,
            roster     = roster,
            logger     = logger,
            frame      = frame,
        })
        col:SetEnabled(true)
        return state, col, rb, frame, logger
    end

    T.RunSuite("EventCollector", {
        {
            name = "Toggle SetEnabled registers and unregisters all events cleanly",
            fn = function()
                local _, col, rb, frame = createHarness()
                T.assert_true(col:IsEnabled())
                T.assert_true(frame:RegisteredCount() > 10, "开启后应注册事件")

                col:SetEnabled(false)
                T.assert_false(col:IsEnabled())
                T.assert_eq(frame:RegisteredCount(), 0, "关闭后必须注销所有事件")

                -- 停录状态下分发事件不应写入
                col:Dispatch("PLAYER_REGEN_DISABLED")
                T.assert_eq(rb:GetCount(), 0)
            end,
        },
        {
            name = "Combat events (regen, encounter, spellcast, unit_combat with Secret degradation, CLEU filtering)",
            fn = function()
                local state, col, rb = createHarness()
                col:Dispatch("PLAYER_REGEN_DISABLED")
                col:Dispatch("ENCOUNTER_START", 101, "拉格纳罗斯")
                col:Dispatch("UNIT_SPELLCAST_SUCCEEDED", "player", "cast-1", 133)
                col:Dispatch("UNIT_COMBAT", "party1", "WOUND", "CRITICAL", MockWoW.MakeSecret(500), 1)
                col:Dispatch("PLAYER_REGEN_ENABLED")

                -- CLEU：陌生人之间的事件应被过滤，队友的事件应被记录
                state.cleuPayload = { 1, "SPELL_DAMAGE", false, "NPC-1", "路人甲", 0, 0, "NPC-2", "野猪", 0, 0, 10, "寒冰箭", 16, 120 }
                col:Dispatch("COMBAT_LOG_EVENT_UNFILTERED")
                T.assert_eq(rb:GetCount(), 5, "陌生人 CLEU 不应记录")

                state.cleuPayload = { 1, "SPELL_HEAL", false, "P-2", "队友牧师", 0, 0, "P-1", "主角法师", 0, 0, 20, "强效治疗术", 2, 850 }
                col:Dispatch("COMBAT_LOG_EVENT_UNFILTERED")
                T.assert_eq(rb:GetCount(), 6)
                T.assert_contains(rb:GetLatest().summary, "强效治疗术")
                T.assert_eq(rb:GetLatest().actor, "队友牧师")
            end,
        },
        {
            name = "Buff & Debuff incremental UNIT_AURA gain, stack update, and fade via cache",
            fn = function()
                local state, col, rb = createHarness()
                state.auras["party1"] = { byId = {} }

                -- 获得 Buff
                col:Dispatch("UNIT_AURA", "party1", {
                    addedAuras = {
                        { auraInstanceID = 501, name = "奥术智慧", isHarmful = false, applications = 1 },
                        { auraInstanceID = 502, name = "暗言术：痛", isHarmful = true,  applications = 1 },
                    },
                })
                T.assert_eq(rb:GetCount(), 2)
                T.assert_eq(rb:GetAt(1).category, "BUFF")
                T.assert_eq(rb:GetAt(2).category, "DEBUFF")

                -- 层数变化
                state.auras["party1"].byId[502] = { auraInstanceID = 502, name = "暗言术：痛", isHarmful = true, applications = 3 }
                col:Dispatch("UNIT_AURA", "party1", { updatedAuraInstanceIDs = { 502 } })
                T.assert_eq(rb:GetCount(), 3)
                T.assert_contains(rb:GetLatest().summary, "x3")

                -- 消失（依赖缓存反查名称）
                col:Dispatch("UNIT_AURA", "party1", { removedAuraInstanceIDs = { 501 } })
                T.assert_eq(rb:GetCount(), 4)
                T.assert_eq(rb:GetLatest().category, "BUFF")
                T.assert_contains(rb:GetLatest().summary, "增益消失: 奥术智慧")
            end,
        },
        {
            name = "Trade state machine records open, items, money, confirm, complete, close",
            fn = function()
                local state, col, rb = createHarness()
                state.units["NPC"] = { name = "队友牧师-无限一服" }
                state.trade.playerItems[1] = { name = "大红药水", qty = 5 }
                state.trade.targetItems[1] = { name = "魔法晶水", qty = 20 }

                col:Dispatch("TRADE_SHOW")
                col:Dispatch("TRADE_PLAYER_ITEM_CHANGED", 1)
                col:Dispatch("TRADE_TARGET_ITEM_CHANGED", 1)
                state.trade.playerMoney = 12345 -- 1金23银45铜
                col:Dispatch("TRADE_MONEY_CHANGED")
                col:Dispatch("TRADE_ACCEPT_UPDATE", 1, 1)
                col:Dispatch("UI_INFO_MESSAGE", 1, "交易完成。")
                col:Dispatch("TRADE_CLOSED")

                T.assert_eq(rb:GetCount(), 7)
                T.assert_eq(rb:GetAt(1).category, "TRADE")
                T.assert_contains(rb:GetAt(4).summary, "1金23银45铜")
                T.assert_contains(rb:GetAt(6).summary, "交易完成")
            end,
        },
        {
            name = "Chat records party/player/whisper and ignores strangers or Secret chat",
            fn = function()
                local _, col, rb = createHarness()
                -- 陌生人说话：忽略
                col:Dispatch("CHAT_MSG_SAY", "求组黑上", "路人乙", nil, nil, nil, nil, nil, nil, nil, nil, nil, "P-99")
                T.assert_eq(rb:GetCount(), 0)

                -- 队友小队说话：记录
                col:Dispatch("CHAT_MSG_PARTY", "蓝满了开怪", "队友牧师-无限一服", nil, nil, nil, nil, nil, nil, nil, nil, nil, "P-2")
                T.assert_eq(rb:GetCount(), 1)
                T.assert_eq(rb:GetLatest().category, "CHAT")
                T.assert_eq(rb:GetLatest().actor, "队友牧师")

                -- Secret Value 聊天：安全跳过不报错
                col:Dispatch("CHAT_MSG_PARTY", MockWoW.MakeSecret("secret"), "队友牧师", nil, nil, nil, nil, nil, nil, nil, nil, nil, "P-2")
                T.assert_eq(rb:GetCount(), 1)

                -- 密语（收到）：记录
                col:Dispatch("CHAT_MSG_WHISPER", "来打团吗", "团长老王", nil, nil, nil, nil, nil, nil, nil, nil, nil, "P-88")
                T.assert_eq(rb:GetCount(), 2)
                T.assert_contains(rb:GetLatest().summary, "来打团吗")
            end,
        },
        {
            name = "UNIT_AURA handles Secret Boolean isFullUpdate and Secret Tables without error",
            fn = function()
                local _, col, rb = createHarness()
                col:Dispatch("UNIT_AURA", "player", {
                    isFullUpdate = MockWoW.MakeSecret(false),
                    addedAuras = MockWoW.MakeSecret({}),
                })
                T.assert_eq(col.stats.errorsCaught, 0, "Secret isFullUpdate 不应触发任何异常")
                T.assert_eq(rb:GetCount(), 0)
            end,
        },
        {
            name = "Mail item and money receiving via TakeInboxItem, TakeInboxMoney, AutoLootMailItem",
            fn = function()
                local state, col, rb = createHarness()
                state.mail.inbox[1] = {
                    sender = "拍卖行",
                    subject = "竞拍成功：黑莲花",
                    money = 50000, -- 5金
                    cod = 0,
                    items = {
                        [1] = { name = "黑莲花", itemID = 13468, count = 3, link = "|cffffffff[黑莲花]|r" },
                    },
                }

                col:Dispatch("MAIL_SHOW")
                _G.TakeInboxItem(1, 1)
                col:Dispatch("MAIL_INBOX_UPDATE")
                T.assert_eq(rb:GetCount(), 1)
                T.assert_eq(rb:GetLatest().category, "LOOT")
                T.assert_eq(rb:GetLatest().subType, "MAIL_ITEM")
                T.assert_contains(rb:GetLatest().summary, "黑莲花")
                T.assert_contains(rb:GetLatest().summary, "x3")
                T.assert_contains(rb:GetLatest().summary, "拍卖行")

                -- AutoLootMailItem 同时收取金币和附件
                state.mail.inbox[2] = {
                    sender = "队友牧师-无限一服",
                    subject = "分金与合剂",
                    money = 12345,
                    cod = 0,
                    items = {
                        [1] = { name = "泰坦合剂", itemID = 13510, count = 1 },
                    },
                }
                _G.AutoLootMailItem(2)
                col:Dispatch("MAIL_SUCCESS")
                T.assert_eq(rb:GetCount(), 3)
                T.assert_eq(rb:GetAt(2).subType, "MAIL_MONEY")
                T.assert_contains(rb:GetAt(2).summary, "1金23银45铜")
                T.assert_eq(rb:GetAt(3).subType, "MAIL_ITEM")
                T.assert_contains(rb:GetAt(3).summary, "泰坦合剂")

                -- 背包满等错误发生时应丢弃待确认领取
                _G.TakeInboxItem(1, 1)
                col:Dispatch("UI_ERROR_MESSAGE", 1, "背包已满")
                col:Dispatch("MAIL_INBOX_UPDATE")
                T.assert_eq(rb:GetCount(), 3, "失败的邮件领取不应写入记录")
            end,
        },
        {
            name = "Loot & error boundary resilience",
            fn = function()
                local _, col, rb = createHarness()
                col:Dispatch("CHAT_MSG_LOOT", "队友牧师获得了物品：[祈福]。")
                T.assert_eq(rb:GetCount(), 1)
                T.assert_eq(rb:GetLatest().category, "LOOT")
                T.assert_eq(rb:GetLatest().actor, "队友牧师")
            end,
        },
    })
end
