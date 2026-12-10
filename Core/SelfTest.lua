-- ForeverEventLog: Core/SelfTest.lua
-- 内置游戏内自检套件：在魔兽世界无限服客户端中输入 /fel test 即可直接验证核心模块正确性
-- 完全使用隔离实例运行，不会污染玩家的真实事件记录与配置。

local _, NS = ...
NS = NS or {}

local SelfTest = {}

local function assertEq(actual, expected, label)
    if actual ~= expected then
        error(string.format("%s: 期望=%s, 实际=%s", label or "assertEq", tostring(expected), tostring(actual)), 2)
    end
end

local function assertTrue(cond, label)
    if not cond then
        error(string.format("%s: 期望为真", label or "assertTrue"), 2)
    end
end

function SelfTest.Run(logger)
    local tests = {
        {
            name = "RingBuffer_CapacityAndEviction",
            fn = function()
                local rb = NS.RingBuffer.New(3)
                rb:Push({ ts = 1, category = "COMBAT", actor = "A", summary = "e1" })
                rb:Push({ ts = 2, category = "BUFF",   actor = "B", summary = "e2" })
                rb:Push({ ts = 3, category = "TRADE",  actor = "C", summary = "e3" })
                rb:Push({ ts = 4, category = "CHAT",   actor = "D", summary = "e4" })
                assertEq(rb:GetCount(), 3, "容量上限")
                assertEq(rb:GetEvictedCount(), 1, "淘汰计数")
                assertEq(rb:GetAt(1).summary, "e2", "最老元素应为e2")
                assertEq(rb:GetLatest().summary, "e4", "最新元素应为e4")
                rb:Clear(false)
                assertEq(rb:GetCount(), 0, "清空后条数")
            end,
        },
        {
            name = "ColorManager_CategoryAndActor",
            fn = function()
                NS.ColorManager.ClearCache()
                local c1 = NS.ColorManager.GetCategoryColor("COMBAT")
                local c2 = NS.ColorManager.GetCategoryColor("BUFF")
                assertTrue(c1.hex ~= c2.hex, "不同事件类型颜色应区分")
                local mageColor = NS.ColorManager.GetActorColor("吉安娜", "MAGE")
                local warColor  = NS.ColorManager.GetActorColor("萨尔", "WARRIOR")
                assertTrue(mageColor.hex ~= warColor.hex, "不同职业角色颜色应区分")
                local h1 = NS.ColorManager.GetActorColor("路人甲", nil)
                local h2 = NS.ColorManager.GetActorColor("路人甲", nil)
                assertEq(h1.hex, h2.hex, "无职业角色哈希配色应稳定一致")
            end,
        },
        {
            name = "QueryEngine_FilterAndSort",
            fn = function()
                local rb = NS.RingBuffer.New(10)
                rb:Push({ ts = 100, category = "COMBAT", actor = "张三", summary = "施放 火球术" })
                rb:Push({ ts = 200, category = "BUFF",   actor = "李四", summary = "获得增益: 智力" })
                rb:Push({ ts = 150, category = "TRADE",  actor = "张三", summary = "交易金币 10金" })
                local qe = NS.QueryEngine.New()

                local res, n = qe:Execute(rb, {
                    categories = { COMBAT = true, BUFF = false, TRADE = true },
                    actor = "张三",
                    search = "火球",
                }, { field = "time", ascending = false })
                assertEq(n, 1, "组合过滤结果数")
                assertEq(res[1].category, "COMBAT", "组合过滤结果类型")

                local sorted, m = qe:Execute(rb, nil, { field = "time", ascending = true })
                assertEq(m, 3, "全量排序数量")
                assertEq(sorted[1].ts, 100, "升序首条")
                assertEq(sorted[3].ts, 200, "升序末条")

                local recent, rCnt = qe:Execute(rb, { timeRangeSec = 60, now = 200 }, { field = "time", ascending = true })
                assertEq(rCnt, 2, "时间预设过滤(前60秒)条数")
                assertEq(recent[1].ts, 150, "时间过滤首条")
            end,
        },
        {
            name = "SecretGuard_SafeFallback",
            fn = function()
                local v, sec = NS.SecretGuard.SafeString("hello", "fallback", "selftest")
                assertEq(v, "hello", "普通字符串透传")
                assertEq(sec, false, "普通字符串非secret")
                local n, nsec = NS.SecretGuard.SafeNumber("42", 0, "selftest")
                assertEq(n, 42, "数字转换")
                assertEq(nsec, false, "普通数字非secret")
                local b, bsec = NS.SecretGuard.SafeBool(true, false, "selftest")
                assertEq(b, true, "普通布尔透传")
                assertEq(bsec, false, "普通布尔非secret")
            end,
        },
        {
            name = "RosterTracker_NormalizeName",
            fn = function()
                assertEq(NS.RosterTracker.NormalizeName("阿尔萨斯-霜之哀伤"), "阿尔萨斯", "跨服名标准化")
                assertEq(NS.RosterTracker.NormalizeName("乌瑟尔"), "乌瑟尔", "本服名保持不变")
            end,
        },
        {
            name = "Logger_RingAndExport",
            fn = function()
                local lg = NS.Logger.New({ maxEntries = 10, level = NS.Constants.LOG_LEVEL.DEBUG, logToChat = false })
                lg:Info("SelfTest", "hello %d", 1)
                lg:Debug("SelfTest", "debug %s", "ok")
                assertEq(lg:GetCount(), 2, "日志条数")
                local lines = lg:ExportLines(1)
                assertEq(#lines, 1, "导出条数限制")
            end,
        },
    }

    local passed, failed = 0, 0
    local failures = {}

    for i = 1, #tests do
        local t = tests[i]
        local ok, err = pcall(t.fn)
        if ok then
            passed = passed + 1
        else
            failed = failed + 1
            failures[#failures + 1] = t.name .. " -> " .. tostring(err)
        end
    end

    if logger then
        if failed == 0 then
            logger:Info("SelfTest", "游戏内自检通过: %d/%d 项成功", passed, #tests)
        else
            logger:Error("SelfTest", "游戏内自检失败: 通过 %d, 失败 %d", passed, failed)
            for i = 1, #failures do
                logger:Error("SelfTest", "  [FAIL] %s", failures[i])
            end
        end
    end

    return passed, failed, failures
end

NS.SelfTest = SelfTest
return SelfTest
