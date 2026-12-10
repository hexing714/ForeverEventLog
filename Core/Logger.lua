-- ForeverEventLog: Core/Logger.lua
-- 分级诊断日志系统：支持环形缓冲留存、聊天框按需输出、离线 SavedVariables 分析

local _, NS = ...
NS = NS or {}

local Constants = NS.Constants
local LOG_LEVEL = (Constants and Constants.LOG_LEVEL) or {
    ERROR = 1, WARN = 2, INFO = 3, DEBUG = 4, TRACE = 5,
}
local LOG_LEVEL_NAMES = (Constants and Constants.LOG_LEVEL_NAMES) or {
    [1] = "ERROR", [2] = "WARN", [3] = "INFO", [4] = "DEBUG", [5] = "TRACE",
}

local LEVEL_COLORS = {
    [1] = "|cffff4444", -- ERROR
    [2] = "|cffffaa00", -- WARN
    [3] = "|cff44ccff", -- INFO
    [4] = "|cffaaaaaa", -- DEBUG
    [5] = "|cff777777", -- TRACE
}

local Logger = {}
Logger.__index = Logger

function Logger.New(opts)
    opts = opts or {}
    local self = setmetatable({}, Logger)
    self.level = opts.level or LOG_LEVEL.INFO
    self.maxEntries = opts.maxEntries or 500
    self.logToChat = opts.logToChat and true or false
    self.chatPrinter = opts.chatPrinter -- 可注入自定义打印器，便于单测
    self.timeProvider = opts.timeProvider or function()
        if type(_G and _G.time) == "function" then
            return _G.time()
        end
        return os and os.time and os.time() or 0
    end
    self.dateProvider = opts.dateProvider or function(fmt, ts)
        if type(_G and _G.date) == "function" then
            return _G.date(fmt, ts)
        end
        return (os and os.date and os.date(fmt, ts)) or "00:00:00"
    end

    -- 环形日志存储，避免无限增长
    self._buf = {}
    self._head = 0
    self._count = 0
    self._seq = 0
    self._inLog = false -- 防递归保护
    self._countsByLevel = { [1] = 0, [2] = 0, [3] = 0, [4] = 0, [5] = 0 }
    return self
end

function Logger:SetLevel(level)
    if type(level) == "string" then
        local upper = string.upper(level)
        if LOG_LEVEL[upper] then
            self.level = LOG_LEVEL[upper]
            return true
        end
        return false
    elseif type(level) == "number" and LOG_LEVEL_NAMES[level] then
        self.level = level
        return true
    end
    return false
end

function Logger:SetLogToChat(enabled)
    self.logToChat = enabled and true or false
end

function Logger:SetMaxEntries(maxEntries)
    if type(maxEntries) == "number" and maxEntries >= 10 then
        self.maxEntries = math.floor(maxEntries)
        self:Clear()
    end
end

local function safeFormat(fmt, ...)
    if select("#", ...) == 0 then
        return tostring(fmt)
    end
    local ok, msg = pcall(string.format, fmt, ...)
    if ok then
        return msg
    end
    return tostring(fmt) .. " [format error]"
end

function Logger:Log(level, moduleName, fmt, ...)
    if level > self.level or self._inLog then
        return false
    end
    self._inLog = true

    local ts = self.timeProvider()
    local timeStr = self.dateProvider("%H:%M:%S", ts)
    local msg = safeFormat(fmt, ...)
    local mod = moduleName or "Core"
    local levelName = LOG_LEVEL_NAMES[level] or "INFO"

    self._seq = self._seq + 1
    self._countsByLevel[level] = (self._countsByLevel[level] or 0) + 1

    -- 写入环形缓冲（原地复用表对象）
    local idx = (self._head % self.maxEntries) + 1
    self._head = idx
    if self._count < self.maxEntries then
        self._count = self._count + 1
    end

    local entry = self._buf[idx]
    if not entry then
        entry = {}
        self._buf[idx] = entry
    end
    entry.seq = self._seq
    entry.ts = ts
    entry.timeStr = timeStr
    entry.level = level
    entry.levelName = levelName
    entry.module = mod
    entry.message = msg

    -- ERROR/WARN 默认输出或开启 logToChat 时输出
    local shouldPrint = self.logToChat or level <= LOG_LEVEL.WARN
    if shouldPrint then
        local color = LEVEL_COLORS[level] or "|cffffffff"
        local line = string.format("|cff00ccff[FEL]|r %s[%s][%s][%s]|r %s", color, timeStr, levelName, mod, msg)
        if type(self.chatPrinter) == "function" then
            pcall(self.chatPrinter, line, entry)
        elseif _G and _G.DEFAULT_CHAT_FRAME and _G.DEFAULT_CHAT_FRAME.AddMessage then
            pcall(_G.DEFAULT_CHAT_FRAME.AddMessage, _G.DEFAULT_CHAT_FRAME, line)
        end
    end

    self._inLog = false
    return true
end

function Logger:Error(mod, fmt, ...) return self:Log(LOG_LEVEL.ERROR, mod, fmt, ...) end
function Logger:Warn(mod, fmt, ...)  return self:Log(LOG_LEVEL.WARN,  mod, fmt, ...) end
function Logger:Info(mod, fmt, ...)  return self:Log(LOG_LEVEL.INFO,  mod, fmt, ...) end
function Logger:Debug(mod, fmt, ...) return self:Log(LOG_LEVEL.DEBUG, mod, fmt, ...) end
function Logger:Trace(mod, fmt, ...) return self:Log(LOG_LEVEL.TRACE, mod, fmt, ...) end

function Logger:GetCount()
    return self._count
end

function Logger:GetStats()
    return {
        totalLogged = self._seq,
        buffered = self._count,
        capacity = self.maxEntries,
        level = LOG_LEVEL_NAMES[self.level] or tostring(self.level),
        errors = self._countsByLevel[LOG_LEVEL.ERROR] or 0,
        warns  = self._countsByLevel[LOG_LEVEL.WARN]  or 0,
        infos  = self._countsByLevel[LOG_LEVEL.INFO]  or 0,
        debugs = self._countsByLevel[LOG_LEVEL.DEBUG] or 0,
        traces = self._countsByLevel[LOG_LEVEL.TRACE] or 0,
    }
end

-- 按时间顺序导出最近 limit 条（纯字符串数组，便于写入 SavedVariables 或打印）
function Logger:ExportLines(limit)
    local out = {}
    if self._count == 0 then
        return out
    end
    local total = self._count
    local n = (limit and limit < total) and limit or total
    -- 计算起始位置（最老元素）
    local oldestIdx = ((self._head - total) % self.maxEntries) + 1
    local skip = total - n
    for i = 0, n - 1 do
        local idx = ((oldestIdx - 1 + skip + i) % self.maxEntries) + 1
        local e = self._buf[idx]
        if e then
            out[#out + 1] = string.format("[%s][%s][%s] %s", e.timeStr, e.levelName, e.module, e.message)
        end
    end
    return out
end

function Logger:Clear()
    for i = 1, #self._buf do
        self._buf[i] = nil
    end
    self._head = 0
    self._count = 0
end

NS.Logger = Logger
return Logger
