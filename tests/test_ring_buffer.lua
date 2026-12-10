-- tests/test_ring_buffer.lua
return function(T, NS)
    local RingBuffer = NS.RingBuffer

    T.RunSuite("RingBuffer", {
        {
            name = "Push and GetAt ordering within capacity",
            fn = function()
                local rb = RingBuffer.New(5)
                rb:Push({ ts = 10, category = "COMBAT", actor = "A", summary = "s1" })
                rb:Push({ ts = 20, category = "BUFF",   actor = "B", summary = "s2" })
                T.assert_eq(rb:GetCount(), 2)
                T.assert_eq(rb:GetEvictedCount(), 0)
                T.assert_eq(rb:GetAt(1).summary, "s1")
                T.assert_eq(rb:GetAt(2).summary, "s2")
                T.assert_eq(rb:GetLatest().summary, "s2")
            end,
        },
        {
            name = "Wrap-around eviction and in-place slot reuse (zero allocation)",
            fn = function()
                local rb = RingBuffer.New(3)
                local firstSlotRef = rb:Push({ ts = 1, category = "COMBAT", actor = "A", summary = "e1" })
                rb:Push({ ts = 2, category = "BUFF",   actor = "B", summary = "e2" })
                rb:Push({ ts = 3, category = "DEBUFF", actor = "C", summary = "e3" })
                local fourthSlotRef = rb:Push({ ts = 4, category = "TRADE", actor = "D", summary = "e4" })

                -- 第 4 次写入必须原地复用第 1 个槽位 table 对象
                T.assert_eq(firstSlotRef, fourthSlotRef, "槽位 table 必须原地复用")
                T.assert_eq(rb:GetCount(), 3)
                T.assert_eq(rb:GetEvictedCount(), 1)
                T.assert_eq(rb:GetAt(1).summary, "e2")
                T.assert_eq(rb:GetAt(2).summary, "e3")
                T.assert_eq(rb:GetAt(3).summary, "e4")
            end,
        },
        {
            name = "ExportSnapshot and ImportSnapshot round-trip",
            fn = function()
                local rb = RingBuffer.New(5)
                for i = 1, 5 do
                    rb:Push({ ts = i * 10, category = "CHAT", actor = "P" .. i, summary = "msg" .. i })
                end
                local snap = rb:ExportSnapshot(3)
                T.assert_eq(#snap, 3)
                T.assert_eq(snap[1].summary, "msg3")
                T.assert_eq(snap[3].summary, "msg5")

                local rb2 = RingBuffer.New(5)
                local imported = rb2:ImportSnapshot(snap)
                T.assert_eq(imported, 3)
                T.assert_eq(rb2:GetAt(1).summary, "msg3")
                T.assert_eq(rb2:GetLatest().summary, "msg5")
            end,
        },
        {
            name = "Resize preserves most recent entries",
            fn = function()
                local rb = RingBuffer.New(10)
                for i = 1, 8 do
                    rb:Push({ ts = i, category = "COMBAT", actor = "A", summary = "m" .. i })
                end
                T.assert_true(rb:Resize(3))
                T.assert_eq(rb:GetCapacity(), 3)
                T.assert_eq(rb:GetCount(), 3)
                T.assert_eq(rb:GetAt(1).summary, "m6")
                T.assert_eq(rb:GetAt(3).summary, "m8")
            end,
        },
        {
            name = "Clear soft vs releaseMemory",
            fn = function()
                local rb = RingBuffer.New(4)
                rb:Push({ ts = 1, category = "COMBAT", actor = "A", summary = "x" })
                rb:Clear(false)
                T.assert_eq(rb:GetCount(), 0)
                T.assert_eq(rb:GetLatest(), nil)
                rb:Push({ ts = 2, category = "BUFF", actor = "B", summary = "y" })
                rb:Clear(true)
                T.assert_eq(rb:GetCount(), 0)
            end,
        },
    })
end
