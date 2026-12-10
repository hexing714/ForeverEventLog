-- ForeverEventLog: Core/ColorManager.lua
-- 负责不同事件类型和不同角色的颜色区分：
-- 1) 事件类型采用高对比度语义色
-- 2) 角色优先采用魔兽职业色，未知职业采用基于角色名确定性哈希的高区分度调色板

local _, NS = ...
NS = NS or {}

local ColorManager = {}

-- 事件大类颜色（RGB 0..1 与 Hex）
ColorManager.CATEGORY_COLORS = {
    COMBAT = { r = 1.00, g = 0.36, b = 0.36, hex = "ffff5c5c" }, -- 战斗：亮红
    BUFF   = { r = 0.30, g = 0.90, b = 0.45, hex = "ff4ce673" }, -- 增益：翠绿
    DEBUFF = { r = 0.80, g = 0.40, b = 1.00, hex = "ffcc66ff" }, -- 减益：紫罗兰
    TRADE  = { r = 1.00, g = 0.82, b = 0.20, hex = "ffffd133" }, -- 交易：金色
    CHAT   = { r = 0.40, g = 0.78, b = 1.00, hex = "ff66c7ff" }, -- 对话：天蓝
    GROUP  = { r = 0.25, g = 0.92, b = 0.86, hex = "ff40ebdb" }, -- 队伍：青色
    LOOT   = { r = 0.64, g = 0.21, b = 0.93, hex = "ffa335ee" }, -- 拾取：史诗紫
    SYSTEM = { r = 0.75, g = 0.75, b = 0.78, hex = "ffbfbfc7" }, -- 系统：浅灰
}

-- 标准职业色兜底表（在游戏内优先读取 RAID_CLASS_COLORS，离线单测使用此表）
ColorManager.FALLBACK_CLASS_COLORS = {
    WARRIOR     = { r = 0.78, g = 0.61, b = 0.43, hex = "ffc79c6e" },
    PALADIN     = { r = 0.96, g = 0.55, b = 0.73, hex = "fff58cba" },
    HUNTER      = { r = 0.67, g = 0.83, b = 0.45, hex = "ffabd473" },
    ROGUE       = { r = 1.00, g = 0.96, b = 0.41, hex = "fffff569" },
    PRIEST      = { r = 1.00, g = 1.00, b = 1.00, hex = "ffffffff" },
    SHAMAN      = { r = 0.00, g = 0.44, b = 0.87, hex = "ff0070de" },
    MAGE        = { r = 0.25, g = 0.78, b = 0.92, hex = "ff40c7eb" },
    WARLOCK     = { r = 0.53, g = 0.53, b = 0.93, hex = "ff8787ed" },
    DRUID       = { r = 1.00, g = 0.49, b = 0.04, hex = "ffff7d0a" },
    DEATHKNIGHT = { r = 0.77, g = 0.12, b = 0.23, hex = "ffc41f3b" },
    MONK        = { r = 0.00, g = 1.00, b = 0.59, hex = "ff00ff96" },
    DEMONHUNTER = { r = 0.64, g = 0.19, b = 0.79, hex = "ffa330c9" },
    EVOKER      = { r = 0.20, g = 0.58, b = 0.50, hex = "ff33937f" },
}

-- 未知职业角色的高辨识度调色板（12色，暗色背景高可读性）
ColorManager.ACTOR_PALETTE = {
    { r = 0.98, g = 0.68, b = 0.36, hex = "fffaad5c" },
    { r = 0.52, g = 0.88, b = 0.98, hex = "ff85e0fa" },
    { r = 0.68, g = 0.95, b = 0.56, hex = "ffadf28f" },
    { r = 0.96, g = 0.58, b = 0.82, hex = "fff594d1" },
    { r = 0.99, g = 0.90, b = 0.45, hex = "fffce673" },
    { r = 0.68, g = 0.66, b = 0.99, hex = "ffada8fc" },
    { r = 0.44, g = 0.94, b = 0.76, hex = "ff70f0c2" },
    { r = 0.98, g = 0.54, b = 0.54, hex = "fffa8a8a" },
    { r = 0.82, g = 0.96, b = 0.42, hex = "ffd1f56b" },
    { r = 0.58, g = 0.78, b = 0.99, hex = "ff94c7fc" },
    { r = 0.94, g = 0.72, b = 0.96, hex = "fff0b8f5" },
    { r = 0.96, g = 0.80, b = 0.58, hex = "fff5cc94" },
}

local DEFAULT_COLOR = { r = 0.85, g = 0.85, b = 0.85, hex = "ffd9d9d9" }

-- 角色颜色缓存（避免高频渲染重复计算哈希）
local actorColorCache = {}

function ColorManager.ClearCache()
    for k in pairs(actorColorCache) do
        actorColorCache[k] = nil
    end
end

-- 将 RGB (0..1) 转换为 WoW AARRGGBB 十六进制字符串
function ColorManager.RGBToHex(r, g, b)
    local ri = math.floor((r or 1) * 255 + 0.5)
    local gi = math.floor((g or 1) * 255 + 0.5)
    local bi = math.floor((b or 1) * 255 + 0.5)
    if ri < 0 then ri = 0 elseif ri > 255 then ri = 255 end
    if gi < 0 then gi = 0 elseif gi > 255 then gi = 255 end
    if bi < 0 then bi = 0 elseif bi > 255 then bi = 255 end
    return string.format("ff%02x%02x%02x", ri, gi, bi)
end

-- 确定性 DJB2 变体字符串哈希（纯 Lua 5.1，无位运算依赖）
function ColorManager.HashString(str)
    local h = 5381
    for i = 1, #str do
        h = (h * 33 + string.byte(str, i)) % 2147483647
    end
    return h
end

function ColorManager.GetCategoryColor(category)
    return ColorManager.CATEGORY_COLORS[category] or DEFAULT_COLOR
end

function ColorManager.GetClassColor(classToken)
    if not classToken or classToken == "" then
        return nil
    end
    local raidColors = _G and _G.RAID_CLASS_COLORS
    if type(raidColors) == "table" and raidColors[classToken] then
        local c = raidColors[classToken]
        return {
            r = c.r or 1,
            g = c.g or 1,
            b = c.b or 1,
            hex = c.colorStr or ColorManager.RGBToHex(c.r, c.g, c.b),
        }
    end
    return ColorManager.FALLBACK_CLASS_COLORS[classToken]
end

-- 获取角色颜色：优先职业色，其次基于角色名的稳定哈希色
function ColorManager.GetActorColor(actorName, classToken)
    local key = (actorName or "") .. "|" .. (classToken or "")
    local cached = actorColorCache[key]
    if cached then
        return cached
    end

    local color = ColorManager.GetClassColor(classToken)
    if not color then
        if actorName and actorName ~= "" then
            local idx = (ColorManager.HashString(actorName) % #ColorManager.ACTOR_PALETTE) + 1
            color = ColorManager.ACTOR_PALETTE[idx]
        else
            color = DEFAULT_COLOR
        end
    end

    actorColorCache[key] = color
    return color
end

-- 包装 WoW 彩色文本 |cAARRGGBBtext|r
function ColorManager.Colorize(text, colorTable)
    local hex = (colorTable and colorTable.hex) or DEFAULT_COLOR.hex
    return "|c" .. hex .. tostring(text or "") .. "|r"
end

function ColorManager.ColorizeCategory(category, label)
    return ColorManager.Colorize(label or category, ColorManager.GetCategoryColor(category))
end

function ColorManager.ColorizeActor(actorName, classToken)
    return ColorManager.Colorize(actorName or "未知", ColorManager.GetActorColor(actorName, classToken))
end

NS.ColorManager = ColorManager
return ColorManager
