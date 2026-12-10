-- tests/test_memory_perf.lua
-- 内存上限与高频事件压测：验证 10,000 条事件写入 2,000 容量环形缓冲区的内存收敛性

return function(T, NS)
    local RingBuffer  = NS.RingBuffer
    local QueryEngine = NS.QueryEngine

    T.RunSuite("MemoryAndPerf", {
        {
            name = "10,000 pushes into 2,000-slot RingBuffer stays bounded in memory and count",
            fn = function()
                collectgarbage("collect")
                local memBefore = collectgarbage("count")

                local rb = RingBuffer.New(2000)
                local cats = NS.Constants.CATEGORY_ORDER
                for i = 1, 10000 do
                    rb:Push({
                        ts         = 1700000000 + i,
                        timeStr    = "12:00:00",
                        category   = cats[(i % #cats) + 1],
                        subType    = "STRESS",
                        actor      = "成员" .. (i % 40),
                        actorClass = "WARRIOR",
                        summary    = "压测事件 #" .. i,
                        detail     = "detail",
                    })
                end

                T.assert_eq(rb:GetCount(), 2000)
                T.assert_eq(rb:GetEvictedCount(), 8000)

                local qe = QueryEngine.New()
                local res, n = qe:Execute(rb, {
                    categories = { COMBAT = true, BUFF = true, DEBUFF = false, TRADE = false, CHAT = false, GROUP = false, LOOT = false, SYSTEM = false },
                    search = "压测事件",
                }, { field = "time", ascending = false })

                T.assert_true(n > 0 and n <= 2000)
                T.assert_true(res[1].ts >= res[n].ts)

                collectgarbage("collect")
                local memAfter = collectgarbage("count")
                local deltaKB = memAfter - memBefore
                print(string.format("    [PERF] 10,000 events -> 2,000 retained | Net Memory Delta: %.1f KB", deltaKB))
                -- 2,000 条记录 + 过滤索引表净增量应远小于 2,500 KB
                T.assert_true(deltaKB < 2500, "净内存增量超出预算: " .. tostring(deltaKB) .. " KB")

                rb:Clear(true)
                collectgarbage("collect")
            end,
        },
    })
end
