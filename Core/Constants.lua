-- ForeverEventLog: Core/Constants.lua
-- 插件全局常量、事件分类定义与默认配置（兼容 WoW Forever 1.60.1 / Interface 16001）

local ADDON_NAME, NS = ...
NS = NS or {}

local Constants = {}

Constants.ADDON_NAME = ADDON_NAME or "ForeverEventLog"
Constants.VERSION = "1.0.0"
Constants.TARGET_INTERFACE = 16001
Constants.DB_SCHEMA_VERSION = 1

-- 事件环形缓冲区容量可配置范围
Constants.MAX_RECORDS_MIN = 200
Constants.MAX_RECORDS_MAX = 100000

-- 事件大类枚举（紧凑字符串，避免重复内存分配）
Constants.CATEGORY = {
    COMBAT = "COMBAT",
    BUFF   = "BUFF",
    DEBUFF = "DEBUFF",
    TRADE  = "TRADE",
    CHAT   = "CHAT",
    GROUP  = "GROUP",
    LOOT   = "LOOT",
    SYSTEM = "SYSTEM",
}

-- 分类显示顺序与中文标签
Constants.CATEGORY_ORDER = {
    "COMBAT",
    "BUFF",
    "DEBUFF",
    "TRADE",
    "CHAT",
    "GROUP",
    "LOOT",
    "SYSTEM",
}

Constants.CATEGORY_LABELS = {
    COMBAT = "战斗",
    BUFF   = "增益",
    DEBUFF = "减益",
    TRADE  = "交易",
    CHAT   = "对话",
    GROUP  = "队伍",
    LOOT   = "拾取",
    SYSTEM = "系统",
}

-- 排序字段枚举
Constants.SORT_FIELD = {
    TIME     = "time",
    CATEGORY = "category",
    ACTOR    = "actor",
}

-- 时间过滤预设（seconds = 0 表示全部时间）
Constants.TIME_PRESETS = {
    { key = "ALL", label = "全部",    seconds = 0 },
    { key = "5M",  label = "前5分",   seconds = 300 },
    { key = "10M", label = "前10分",  seconds = 600 },
    { key = "30M", label = "前30分",  seconds = 1800 },
    { key = "1H",  label = "前1小时", seconds = 3600 },
    { key = "3H",  label = "前3小时", seconds = 10800 },
}

-- 日志级别
Constants.LOG_LEVEL = {
    ERROR = 1,
    WARN  = 2,
    INFO  = 3,
    DEBUG = 4,
    TRACE = 5,
}

Constants.LOG_LEVEL_NAMES = {
    [1] = "ERROR",
    [2] = "WARN",
    [3] = "INFO",
    [4] = "DEBUG",
    [5] = "TRACE",
}

-- 默认配置（全局 SavedVariables）
Constants.DEFAULT_CONFIG = {
    schemaVersion     = Constants.DB_SCHEMA_VERSION,
    enabled           = true,       -- 是否开启事件记录
    maxRecords        = 2000,       -- 环形缓冲区最大记录数（内存优化核心参数）
    persistRecords    = false,      -- 登出时是否保存事件记录到 SavedVariables（默认关闭以防 WTF 膨胀）
    maxPersistRecords = 300,        -- 若开启持久化，最多落盘条数
    logLevel          = Constants.LOG_LEVEL.INFO,
    logToChat         = false,      -- 是否同步输出 INFO/DEBUG 日志到聊天框
    maxDiagLogs       = 500,        -- 诊断日志环形缓冲容量
    persistDiagLogs   = true,       -- 登出时保留最近诊断日志供离线排查
    uiRefreshInterval = 0.15,       -- UI 节流刷新间隔（秒）
    autoScroll        = true,       -- 新事件到达时是否自动滚动（仅降序顶部或升序底部）
    showMinimapButton = true,
    window = {
        width  = 860,
        height = 552,
        point  = "CENTER",
        x      = 0,
        y      = 0,
    },
    filters = {
        categories = {
            COMBAT = true,
            BUFF   = true,
            DEBUFF = true,
            TRADE  = true,
            CHAT   = true,
            GROUP  = true,
            LOOT   = true,
            SYSTEM = true,
        },
        actor        = "ALL", -- "ALL" | "PLAYER" | 具体角色名
        search       = "",
        timeRangeSec = 0,     -- 0 = 全部时间; >0 = 最近 N 秒（如 600 = 前10分钟）
        timeStart    = "",    -- 自定义起始时间 "HH:MM" 或 "HH:MM:SS"
        timeEnd      = "",    -- 自定义结束时间 "HH:MM" 或 "HH:MM:SS"
    },
    sort = {
        field     = Constants.SORT_FIELD.TIME,
        ascending = false, -- 默认最新事件置顶
    },
}

-- 工具：浅拷贝与递归默认合并（仅填充缺失键）
function Constants.MergeDefaults(target, defaults)
    if type(target) ~= "table" then
        target = {}
    end
    for k, v in pairs(defaults) do
        if type(v) == "table" then
            if type(target[k]) ~= "table" then
                target[k] = {}
            end
            Constants.MergeDefaults(target[k], v)
        elseif target[k] == nil then
            target[k] = v
        end
    end
    return target
end

NS.Constants = Constants
return Constants
