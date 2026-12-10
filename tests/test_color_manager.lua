-- tests/test_color_manager.lua
return function(T, NS)
    local CM = NS.ColorManager

    T.RunSuite("ColorManager", {
        {
            name = "All event categories have distinct colors",
            fn = function()
                local seen = {}
                local order = NS.Constants.CATEGORY_ORDER
                for i = 1, #order do
                    local cat = order[i]
                    local c = CM.GetCategoryColor(cat)
                    T.assert_true(c and c.hex ~= nil, "category has hex")
                    T.assert_false(seen[c.hex], "duplicate category color: " .. cat)
                    seen[c.hex] = true
                end
            end,
        },
        {
            name = "Class color takes precedence and differs by class",
            fn = function()
                CM.ClearCache()
                local mage = CM.GetActorColor("吉安娜", "MAGE")
                local war  = CM.GetActorColor("瓦里安", "WARRIOR")
                local pal  = CM.GetActorColor("乌瑟尔", "PALADIN")
                T.assert_neq(mage.hex, war.hex)
                T.assert_neq(war.hex, pal.hex)
            end,
        },
        {
            name = "Unknown class actor gets deterministic hash palette color",
            fn = function()
                CM.ClearCache()
                local c1 = CM.GetActorColor("神秘队友", nil)
                CM.ClearCache()
                local c2 = CM.GetActorColor("神秘队友", nil)
                T.assert_eq(c1.hex, c2.hex, "同一角色名应稳定映射同一颜色")
            end,
        },
        {
            name = "Colorize wraps WoW escape sequence",
            fn = function()
                local str = CM.ColorizeCategory("TRADE", "[交易]")
                T.assert_contains(str, "|cff")
                T.assert_contains(str, "[交易]|r")
                T.assert_eq(CM.RGBToHex(1, 0, 0.5), "ffff0080")
            end,
        },
    })
end
