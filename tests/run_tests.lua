-- tests/run_tests.lua
-- 本地命令行一键运行全部单元测试：
--   lua tests/run_tests.lua
--   或 luajit tests/run_tests.lua

local function getRootDir()
    local info = debug and debug.getinfo(1, "S")
    local src = info and info.source or ""
    if string.sub(src, 1, 1) == "@" then
        src = string.sub(src, 2)
    end
    local dir = string.match(src, "^(.*)[/\\]tests[/\\]run_tests%.lua$")
    return dir or "."
end

local rootDir = getRootDir()
local T       = dofile(rootDir .. "/tests/test_runner.lua")
local MockWoW = dofile(rootDir .. "/tests/mock_wow_api.lua")

MockWoW.Install()
local NS = T.LoadAddonModules(rootDir)

local suites = {
    "tests/test_ring_buffer.lua",
    "tests/test_logger.lua",
    "tests/test_color_manager.lua",
    "tests/test_secret_guard.lua",
    "tests/test_query_engine.lua",
    "tests/test_roster_tracker.lua",
    "tests/test_event_collector.lua",
    "tests/test_memory_perf.lua",
}

for i = 1, #suites do
    local suiteFn = dofile(rootDir .. "/" .. suites[i])
    suiteFn(T, NS, MockWoW)
end

-- 同时验证内置游戏内 SelfTest 模块
T.RunSuite("InGameSelfTest", {
    {
        name = "Core/SelfTest.Run passes all checks",
        fn = function()
            local passed, failed = NS.SelfTest.Run(nil)
            T.assert_eq(failed, 0, "SelfTest should have 0 failures")
            T.assert_true(passed >= 6, "SelfTest should run at least 6 checks")
        end,
    },
})

local ok = T.PrintSummary()
if not ok then
    os.exit(1)
end
