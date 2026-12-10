-- tests/test_logger.lua
return function(T, NS)
    local Logger = NS.Logger
    local LOG_LEVEL = NS.Constants.LOG_LEVEL

    T.RunSuite("Logger", {
        {
            name = "Level filtering and stats counting",
            fn = function()
                local printed = {}
                local lg = Logger.New({
                    level = LOG_LEVEL.INFO,
                    maxEntries = 20,
                    logToChat = false,
                    chatPrinter = function(line) printed[#printed + 1] = line end,
                })

                T.assert_true(lg:Error("Mod", "err %d", 1))
                T.assert_true(lg:Warn("Mod", "warn"))
                T.assert_true(lg:Info("Mod", "info"))
                T.assert_false(lg:Debug("Mod", "debug ignored"))

                T.assert_eq(lg:GetCount(), 3)
                -- logToChat=false 时仅 ERROR 和 WARN 打印到聊天框
                T.assert_eq(#printed, 2)
                local st = lg:GetStats()
                T.assert_eq(st.errors, 1)
                T.assert_eq(st.warns, 1)
                T.assert_eq(st.infos, 1)
                T.assert_eq(st.debugs, 0)
            end,
        },
        {
            name = "Ring buffer overwrite and ExportLines limit",
            fn = function()
                local lg = Logger.New({ level = LOG_LEVEL.TRACE, maxEntries = 3, logToChat = false })
                for i = 1, 5 do
                    lg:Info("Ring", "line_%d", i)
                end
                T.assert_eq(lg:GetCount(), 3)
                local all = lg:ExportLines()
                T.assert_eq(#all, 3)
                T.assert_contains(all[1], "line_3")
                T.assert_contains(all[3], "line_5")

                local last2 = lg:ExportLines(2)
                T.assert_eq(#last2, 2)
                T.assert_contains(last2[1], "line_4")
                T.assert_contains(last2[2], "line_5")
            end,
        },
        {
            name = "Malformed format string does not throw",
            fn = function()
                local lg = Logger.New({ level = LOG_LEVEL.INFO, maxEntries = 10, logToChat = false })
                T.assert_true(lg:Info("Safe", "bad %d", "not_a_number"))
                local lines = lg:ExportLines(1)
                T.assert_contains(lines[1], "format error")
            end,
        },
    })
end
