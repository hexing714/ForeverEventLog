-- ForeverEventLog: Init.lua
-- 插件总入口：生命周期管理、SavedVariables 持久化、斜杠命令与诊断输出

local ADDON_NAME, NS = ...
NS = NS or {}

local Constants      = NS.Constants
local SecretGuard    = NS.SecretGuard
local Logger         = NS.Logger
local RingBuffer     = NS.RingBuffer
local RosterTracker  = NS.RosterTracker
local EventCollector = NS.EventCollector
local MainFrame      = NS.MainFrame
local MinimapButton  = NS.MinimapButton
local SelfTest       = NS.SelfTest

local App = {
    initialized = false,
}

local function printChat(msg)
    if DEFAULT_CHAT_FRAME and DEFAULT_CHAT_FRAME.AddMessage then
        DEFAULT_CHAT_FRAME:AddMessage("|cff00ccff[ForeverEventLog]|r " .. tostring(msg))
    end
end

function App:Initialize()
    if self.initialized then
        return
    end
    self.initialized = true

    -- 1. 初始化 SavedVariables
    ForeverEventLogDB = Constants.MergeDefaults(ForeverEventLogDB, Constants.DEFAULT_CONFIG)
    ForeverEventLogCharDB = ForeverEventLogCharDB or {}
    self.db = ForeverEventLogDB

    -- 校验并夹紧事件记录上限范围
    local minRec = Constants.MAX_RECORDS_MIN or 200
    local maxRec = Constants.MAX_RECORDS_MAX or 100000
    local savedCap = tonumber(self.db.maxRecords) or Constants.DEFAULT_CONFIG.maxRecords
    if savedCap < minRec then
        savedCap = minRec
    elseif savedCap > maxRec then
        savedCap = maxRec
    end
    self.db.maxRecords = math.floor(savedCap)

    -- 2. 初始化诊断日志系统
    self.logger = Logger.New({
        level      = self.db.logLevel,
        maxEntries = self.db.maxDiagLogs,
        logToChat  = self.db.logToChat,
    })

    local caps = SecretGuard.GetCapabilities()
    self.logger:Info("Init", "插件启动 v%s (目标Interface=%d) | 能力探测: issecret=%s, C_UnitAuras=%s, CLEU=%s",
        Constants.VERSION, Constants.TARGET_INTERFACE,
        tostring(caps.hasIsSecretValue), tostring(caps.hasCUnitAuras), tostring(caps.hasCombatLogAPI))

    -- 3. 初始化环形缓冲区（按需恢复持久化记录）
    self.ringBuffer = RingBuffer.New(self.db.maxRecords)
    if self.db.persistRecords and type(ForeverEventLogCharDB.records) == "table" then
        local imported = self.ringBuffer:ImportSnapshot(ForeverEventLogCharDB.records)
        self.logger:Info("Init", "从角色存档恢复 %d 条历史事件", imported)
    end

    -- 4. 初始化队伍追踪器与事件采集器
    self.roster = RosterTracker.New(self.logger)
    self.eventFrame = CreateFrame("Frame", "ForeverEventLogEventFrame")
    self.collector = EventCollector.New({
        ringBuffer = self.ringBuffer,
        roster     = self.roster,
        logger     = self.logger,
        frame      = self.eventFrame,
        onRecord   = function()
            if self.ui then
                self.ui:MarkDirty(false)
            end
        end,
    })

    self.eventFrame:SetScript("OnEvent", function(_, event, ...)
        self.collector:Dispatch(event, ...)
    end)

    -- 5. 初始化 UI 与小地图按钮
    self.ui = MainFrame.New(self)
    self.minimapBtn = MinimapButton.Create(self)

    -- 6. 按配置启停记录
    self.collector:SetEnabled(self.db.enabled)
    self.ui:UpdateRecordButton()

    -- 7. 注册斜杠命令
    self:RegisterSlashCommands()

    printChat(string.format("v%s 已加载（记录状态: %s）。输入 |cffffff00/fel|r 打开窗口，|cffffff00/fel help|r 查看命令。",
        Constants.VERSION, self.db.enabled and "|cff4ce673开启|r" or "|cffff5c5c暂停|r"))
end

function App:OnPlayerLogin()
    if not self.initialized then return end
    self.roster:Refresh()
    if self.collector:IsEnabled() then
        self.collector:SnapshotUnitAuras("player")
        self.collector:Record(Constants.CATEGORY.SYSTEM, "LOGIN",
            self.roster:GetPlayerName(), self.roster:GetPlayerClass(), self.roster.playerGuid,
            "", "玩家登录，事件记录器就绪", "模式: " .. self.roster.groupType)
    end
end

function App:OnPlayerLogout()
    if not self.initialized then return end
    self.logger:Info("Init", "玩家登出，执行数据收尾 (已记录=%d, 诊断日志=%d)",
        self.ringBuffer:GetCount(), self.logger:GetCount())

    if self.db.persistRecords then
        ForeverEventLogCharDB.records = self.ringBuffer:ExportSnapshot(self.db.maxPersistRecords or 300)
    else
        ForeverEventLogCharDB.records = nil
    end

    if self.db.persistDiagLogs then
        ForeverEventLogDB.lastDiagLogs = self.logger:ExportLines(200)
    else
        ForeverEventLogDB.lastDiagLogs = nil
    end
end

function App:ToggleWindow()
    if self.ui then
        self.ui:Toggle()
    end
end

function App:SetRecording(enabled)
    local nextState = enabled and true or false
    self.db.enabled = nextState
    self.collector:SetEnabled(nextState)
    if self.ui then
        self.ui:UpdateRecordButton()
    end
    printChat("事件记录已" .. (nextState and "|cff4ce673开启|r" or "|cffff5c5c暂停|r"))
end

function App:ToggleRecording()
    self:SetRecording(not self.collector:IsEnabled())
end

function App:ClearRecords(releaseMemory)
    local before = self.ringBuffer:GetCount()
    self.ringBuffer:Clear(releaseMemory and true or false)
    if self.ui then
        self.ui:MarkDirty(true)
        if self.ui.frame:IsShown() then
            self.ui:RefreshNow()
        end
    end
    self.logger:Info("App", "手动清理记录完成: 清除 %d 条 (releaseMemory=%s)", before, tostring(releaseMemory and true or false))
    printChat(string.format("已清空 %d 条事件记录。", before))
end

function App:SetMaxRecords(value)
    local minRec = Constants.MAX_RECORDS_MIN or 200
    local maxRec = Constants.MAX_RECORDS_MAX or 100000
    local cap = tonumber(value)
    if not cap or cap < minRec or cap > maxRec then
        return false, string.format("事件上限必须在 %d 到 %d 之间", minRec, maxRec)
    end
    cap = math.floor(cap)
    self.db.maxRecords = cap
    self.ringBuffer:Resize(cap)
    if self.ui then
        self.ui:MarkDirty(false)
        if self.ui.frame and self.ui.frame:IsShown() then
            self.ui:RefreshNow()
        end
    end
    self.logger:Info("App", "缓冲区容量调整为 %d", cap)
    printChat("事件上限已调整为 " .. cap .. " 条。")
    return true
end

function App:PrintDiagnostics()
    local logStats = self.logger:GetStats()
    local colStats = self.collector.stats
    local memKB = 0
    if type(UpdateAddOnMemoryUsage) == "function" and type(GetAddOnMemoryUsage) == "function" then
        pcall(UpdateAddOnMemoryUsage)
        local ok, m = pcall(GetAddOnMemoryUsage, Constants.ADDON_NAME)
        if ok and m then memKB = m end
    end

    printChat("===== 诊断摘要 =====")
    printChat(string.format("状态: %s | 缓冲区: %d/%d (已淘汰 %d) | 内存: %.1f KB",
        self.collector:IsEnabled() and "记录中" or "已暂停",
        self.ringBuffer:GetCount(), self.ringBuffer:GetCapacity(),
        self.ringBuffer:GetEvictedCount(), memKB))
    printChat(string.format("事件统计: 收到=%d, 写入=%d, 捕获异常=%d, CLEU注册=%s",
        colStats.eventsReceived, colStats.recordsWritten, colStats.errorsCaught,
        tostring(self.collector.cleuRegistered)))
    printChat(string.format("Secret防护拦截: 总计=%d | 日志级别=%s (总计=%d, ERROR=%d, WARN=%d)",
        SecretGuard.stats.totalBlocked, logStats.level, logStats.totalLogged, logStats.errors, logStats.warns))
end

function App:DumpLogs(limit)
    local lines = self.logger:ExportLines(limit or 20)
    printChat(string.format("===== 最近 %d 条诊断日志 =====", #lines))
    for i = 1, #lines do
        if DEFAULT_CHAT_FRAME and DEFAULT_CHAT_FRAME.AddMessage then
            DEFAULT_CHAT_FRAME:AddMessage("|cff88aacc" .. lines[i] .. "|r")
        end
    end
end

function App:RegisterSlashCommands()
    SLASH_FOREVEREVENTLOG1 = "/fel"
    SLASH_FOREVEREVENTLOG2 = "/eventlog"
    SlashCmdList["FOREVEREVENTLOG"] = function(msg)
        msg = tostring(msg or "")
        local cmd, arg = string.match(msg, "^%s*(%S+)%s*(.-)%s*$")
        cmd = cmd and string.lower(cmd) or ""

        if cmd == "" or cmd == "show" or cmd == "ui" then
            self:ToggleWindow()
        elseif cmd == "start" or cmd == "on" then
            self:SetRecording(true)
        elseif cmd == "stop" or cmd == "off" then
            self:SetRecording(false)
        elseif cmd == "toggle" then
            self:ToggleRecording()
        elseif cmd == "clear" then
            self:ClearRecords(arg == "gc")
        elseif cmd == "max" then
            local ok = self:SetMaxRecords(arg)
            if not ok then
                printChat(string.format("用法: /fel max <%d-%d>",
                    Constants.MAX_RECORDS_MIN or 200, Constants.MAX_RECORDS_MAX or 100000))
            end
        elseif cmd == "loglevel" then
            if self.logger:SetLevel(arg) then
                self.db.logLevel = self.logger.level
                printChat("日志级别已设置为: " .. string.upper(arg))
            else
                printChat("用法: /fel loglevel <error|warn|info|debug|trace>")
            end
        elseif cmd == "logchat" then
            local flag = (arg == "on" or arg == "1" or arg == "true")
            self.db.logToChat = flag
            self.logger:SetLogToChat(flag)
            printChat("聊天框实时日志输出: " .. (flag and "开启" or "关闭"))
        elseif cmd == "diag" then
            self:PrintDiagnostics()
        elseif cmd == "dump" then
            self:DumpLogs(tonumber(arg) or 20)
        elseif cmd == "test" then
            local passed, failed = SelfTest.Run(self.logger)
            printChat(string.format("游戏内自检完成: 通过 %d 项, 失败 %d 项 (详情可 /fel dump 查看)", passed, failed))
        else
            printChat("可用命令:")
            printChat("  /fel              - 打开/关闭事件查看窗口")
            printChat("  /fel start|stop   - 开启或暂停事件记录")
            printChat("  /fel clear [gc]   - 清空历史事件 (加 gc 立即释放槽位引用)")
            printChat(string.format("  /fel max <N>      - 调整最大缓存条数 (%d~%d)",
                Constants.MAX_RECORDS_MIN or 200, Constants.MAX_RECORDS_MAX or 100000))
            printChat("  /fel diag         - 查看运行状态、内存与 Secret 拦截诊断")
            printChat("  /fel dump [N]     - 打印最近 N 条诊断日志")
            printChat("  /fel loglevel <L> - 设置日志级别 (error/warn/info/debug/trace)")
            printChat("  /fel logchat on|off - 开关聊天框实时日志")
            printChat("  /fel test         - 运行内置游戏内单元测试")
        end
    end
end

-- 启动引导帧
local bootFrame = CreateFrame("Frame")
bootFrame:RegisterEvent("ADDON_LOADED")
bootFrame:RegisterEvent("PLAYER_LOGIN")
bootFrame:RegisterEvent("PLAYER_LOGOUT")
bootFrame:SetScript("OnEvent", function(_, event, arg1)
    if event == "ADDON_LOADED" and arg1 == ADDON_NAME then
        App:Initialize()
    elseif event == "PLAYER_LOGIN" then
        App:OnPlayerLogin()
    elseif event == "PLAYER_LOGOUT" then
        App:OnPlayerLogout()
    end
end)

NS.App = App
_G.ForeverEventLog = App
