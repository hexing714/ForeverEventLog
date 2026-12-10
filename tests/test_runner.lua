-- tests/test_runner.lua
-- 轻量纯 Lua 5.1 单元测试框架（零外部依赖，兼容 lua5.1 / luajit / lua5.4）

local TestRunner = {}

TestRunner.passed = 0
TestRunner.failed = 0
TestRunner.failures = {}

function TestRunner.Reset()
    TestRunner.passed = 0
    TestRunner.failed = 0
    TestRunner.failures = {}
end

function TestRunner.assert_eq(actual, expected, msg)
    if actual ~= expected then
        error(string.format("%s | expected=%s, actual=%s", msg or "assert_eq", tostring(expected), tostring(actual)), 2)
    end
end

function TestRunner.assert_neq(actual, unexpected, msg)
    if actual == unexpected then
        error(string.format("%s | unexpected equal value=%s", msg or "assert_neq", tostring(actual)), 2)
    end
end

function TestRunner.assert_true(cond, msg)
    if not cond then
        error(string.format("%s | expected truthy, got=%s", msg or "assert_true", tostring(cond)), 2)
    end
end

function TestRunner.assert_false(cond, msg)
    if cond then
        error(string.format("%s | expected falsy, got=%s", msg or "assert_false", tostring(cond)), 2)
    end
end

function TestRunner.assert_contains(haystack, needle, msg)
    if type(haystack) ~= "string" or not string.find(haystack, needle, 1, true) then
        error(string.format("%s | '%s' not found in '%s'", msg or "assert_contains", tostring(needle), tostring(haystack)), 2)
    end
end

function TestRunner.RunSuite(suiteName, cases)
    print(string.format("\n[SUITE] %s (%d cases)", suiteName, #cases))
    for i = 1, #cases do
        local c = cases[i]
        local ok, err = pcall(c.fn, TestRunner)
        if ok then
            TestRunner.passed = TestRunner.passed + 1
            print(string.format("  PASS  %s", c.name))
        else
            TestRunner.failed = TestRunner.failed + 1
            local record = string.format("%s :: %s -> %s", suiteName, c.name, tostring(err))
            TestRunner.failures[#TestRunner.failures + 1] = record
            print(string.format("  FAIL  %s (%s)", c.name, tostring(err)))
        end
    end
end

function TestRunner.PrintSummary()
    print("\n========================================")
    print(string.format("TOTAL: %d passed, %d failed", TestRunner.passed, TestRunner.failed))
    if #TestRunner.failures > 0 then
        print("Failures:")
        for i = 1, #TestRunner.failures do
            print("  - " .. TestRunner.failures[i])
        end
    end
    print("========================================")
    return TestRunner.failed == 0
end

-- 加载插件源码模块到共享命名空间 NS
function TestRunner.LoadAddonModules(rootDir)
    local NS = {}
    local files = {
        "Core/Constants.lua",
        "Core/SecretGuard.lua",
        "Core/Logger.lua",
        "Core/RingBuffer.lua",
        "Core/ColorManager.lua",
        "Core/QueryEngine.lua",
        "Core/RosterTracker.lua",
        "Core/EventCollector.lua",
        "Core/SelfTest.lua",
    }
    local prefix = (rootDir and rootDir ~= "") and (rootDir .. "/") or ""
    for i = 1, #files do
        local chunk, err = loadfile(prefix .. files[i])
        if not chunk then
            error("Failed to load " .. files[i] .. ": " .. tostring(err))
        end
        chunk("ForeverEventLog", NS)
    end
    return NS
end

return TestRunner
