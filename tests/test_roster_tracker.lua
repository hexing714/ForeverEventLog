-- tests/test_roster_tracker.lua
return function(T, NS, MockWoW)
    local RosterTracker = NS.RosterTracker

    T.RunSuite("RosterTracker", {
        {
            name = "Tracks player, party members, cross-realm names, and join/leave diffs",
            fn = function()
                local state = MockWoW.Install()
                state.units["player"] = { name = "大法师-无限一服", guid = "Player-1", classToken = "MAGE" }
                state.units["party1"] = { name = "防战-无限二服",   guid = "Player-2", classToken = "WARRIOR" }
                state.inGroup = true
                state.numMembers = 2

                local roster = RosterTracker.New()
                local joined, left = roster:Refresh()
                T.assert_eq(roster.groupType, "PARTY")
                T.assert_eq(roster.memberCount, 2)
                T.assert_eq(roster:GetPlayerName(), "大法师")
                T.assert_eq(#joined, 1)
                T.assert_eq(joined[1].name, "防战")
                T.assert_eq(#left, 0)

                -- FindMember 支持带跨服后缀或 GUID 查找
                T.assert_true(roster:FindMember("防战-无限二服", nil) ~= nil)
                T.assert_true(roster:FindMember(nil, "Player-2") ~= nil)
                T.assert_eq(roster:FindMember("陌生人", "Player-999"), nil)

                -- 队友离队检测
                state.units["party1"] = nil
                state.inGroup = false
                state.numMembers = 0
                local joined2, left2 = roster:Refresh()
                T.assert_eq(roster.groupType, "SOLO")
                T.assert_eq(#joined2, 0)
                T.assert_eq(#left2, 1)
                T.assert_eq(left2[1].name, "防战")
            end,
        },
        {
            name = "Skips raid members with secret unit identity safely",
            fn = function()
                local state = MockWoW.Install()
                state.units["player"] = { name = "牧师", guid = "P-1", classToken = "PRIEST" }
                state.units["raid1"]  = { name = "牧师", guid = "P-1", classToken = "PRIEST" }
                state.units["raid2"]  = { name = MockWoW.MakeSecret("隐藏队友"), secretIdentity = true }
                state.inRaid = true
                state.inGroup = true
                state.numMembers = 2

                local roster = RosterTracker.New()
                roster:Refresh()
                T.assert_eq(roster.groupType, "RAID")
                T.assert_eq(roster.memberCount, 1)
            end,
        },
    })
end
