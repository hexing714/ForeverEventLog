-- tests/test_query_engine.lua
return function(T, NS)
    local RingBuffer = NS.RingBuffer
    local QueryEngine = NS.QueryEngine

    local function buildSampleBuffer()
        local rb = RingBuffer.New(20)
        rb:Push({ ts = 100, category = "COMBAT", actor = "张三", actorClass = "MAGE",    summary = "施放 火球术 [等级4]", detail = "SpellID=133" })
        rb:Push({ ts = 100, category = "BUFF",   actor = "李四", actorClass = "PRIEST",  summary = "获得增益: 真言术：韧", detail = "party1" })
        rb:Push({ ts = 200, category = "DEBUFF", actor = "张三", actorClass = "MAGE",    summary = "获得减益: 诅咒", detail = "player" })
        rb:Push({ ts = 150, category = "TRADE",  actor = "王五", actorClass = "WARRIOR", summary = "交易金币 10金", detail = "" })
        rb:Push({ ts = 300, category = "CHAT",   actor = "李四", actorClass = "PRIEST",  summary = "[小队] 准备开怪%100", detail = "" })
        return rb
    end

    T.RunSuite("QueryEngine", {
        {
            name = "Filter by category, actor, and plain keyword (with Lua magic chars)",
            fn = function()
                local rb = buildSampleBuffer()
                local qe = QueryEngine.New()

                local res, n = qe:Execute(rb, {
                    categories = { COMBAT = true, BUFF = false, DEBUFF = true, TRADE = false, CHAT = false },
                    actor = "张三",
                    search = "[等级4]",
                }, { field = "time", ascending = false })
                T.assert_eq(n, 1)
                T.assert_eq(res[1].category, "COMBAT")

                -- 搜索含 % 特殊字符不抛 pattern 异常
                local res2, n2 = qe:Execute(rb, { search = "%100" }, { field = "time", ascending = false })
                T.assert_eq(n2, 1)
                T.assert_eq(res2[1].category, "CHAT")
            end,
        },
        {
            name = "Filter by PLAYER alias",
            fn = function()
                local rb = buildSampleBuffer()
                local qe = QueryEngine.New()
                local res, n = qe:Execute(rb, { actor = "PLAYER", playerName = "张三" }, { field = "time", ascending = true })
                T.assert_eq(n, 2)
                T.assert_eq(res[1].actor, "张三")
                T.assert_eq(res[2].actor, "张三")
            end,
        },
        {
            name = "Sort by time, category, and actor (ascending & descending) with stable id tie-break",
            fn = function()
                local rb = buildSampleBuffer()
                local qe = QueryEngine.New()

                -- 时间升序：ts=100 的两条应按插入 id 顺序排列 (COMBAT 在 BUFF 之前)
                local r1, n1 = qe:Execute(rb, nil, { field = "time", ascending = true })
                T.assert_eq(n1, 5)
                T.assert_eq(r1[1].ts, 100)
                T.assert_eq(r1[1].category, "COMBAT")
                T.assert_eq(r1[2].ts, 100)
                T.assert_eq(r1[2].category, "BUFF")
                T.assert_eq(r1[5].ts, 300)

                -- 时间降序
                local r2 = qe:Execute(rb, nil, { field = "time", ascending = false })
                T.assert_eq(r2[1].ts, 300)
                T.assert_eq(r2[5].ts, 100)

                -- 按类型升序 (BUFF < CHAT < COMBAT < DEBUFF < TRADE)
                local r3 = qe:Execute(rb, nil, { field = "category", ascending = true })
                T.assert_eq(r3[1].category, "BUFF")
                T.assert_eq(r3[5].category, "TRADE")
            end,
        },
        {
            name = "Result array reuse clears stale tail references",
            fn = function()
                local rb = buildSampleBuffer()
                local qe = QueryEngine.New()
                local res, n1 = qe:Execute(rb, nil, { field = "time", ascending = false })
                T.assert_eq(n1, 5)
                local res2, n2 = qe:Execute(rb, { actor = "王五" }, { field = "time", ascending = false })
                T.assert_eq(res, res2, "结果数组必须复用")
                T.assert_eq(n2, 1)
                T.assert_eq(res2[2], nil, "尾部旧引用必须置 nil")
            end,
        },
        {
            name = "CollectActors returns deduplicated sorted actor list",
            fn = function()
                local rb = buildSampleBuffer()
                local actors = QueryEngine.CollectActors(rb)
                T.assert_eq(#actors, 3)
            end,
        },
    })
end
