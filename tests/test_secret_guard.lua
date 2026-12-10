-- tests/test_secret_guard.lua
return function(T, NS, MockWoW)
    local SG = NS.SecretGuard

    T.RunSuite("SecretGuard", {
        {
            name = "Intercepts mock Secret Values without raising errors",
            fn = function()
                local state = MockWoW.Install()
                SG.ResetStats()

                local secStr = MockWoW.MakeSecret("hidden_chat")
                local secNum = MockWoW.MakeSecret(9999)

                T.assert_true(SG.IsSecret(secStr))
                T.assert_false(SG.IsSecret("normal"))

                local s, isSec1 = SG.SafeString(secStr, "[REDACTED]", "test_chat")
                T.assert_eq(s, "[REDACTED]")
                T.assert_true(isSec1)

                local n, isSec2 = SG.SafeNumber(secNum, -1, "test_dmg")
                T.assert_eq(n, -1)
                T.assert_true(isSec2)

                local secBool = MockWoW.MakeSecret(true)
                local b, isSec3 = SG.SafeBool(secBool, false, "test_bool")
                T.assert_eq(b, false)
                T.assert_true(isSec3)

                local secTbl = MockWoW.MakeSecret({ 1, 2 })
                local t, isSec4 = SG.SafeTable(secTbl, "test_tbl")
                T.assert_eq(t, nil)
                T.assert_true(isSec4)

                state.units["raid1"] = { name = "SecretUnit", secretIdentity = true }
                T.assert_true(SG.IsUnitIdentitySecret("raid1"))
                T.assert_eq(SG.stats.totalBlocked, 5)
            end,
        },
        {
            name = "Passes through normal values untouched",
            fn = function()
                MockWoW.Install()
                local s, sec1 = SG.SafeString("火球术", "fallback", "spell")
                T.assert_eq(s, "火球术")
                T.assert_false(sec1)

                local n, sec2 = SG.SafeNumber("1234", 0, "dmg")
                T.assert_eq(n, 1234)
                T.assert_false(sec2)
            end,
        },
    })
end
