-- ForeverEventLog: Core/QueryEngine.lua
-- 多维过滤（事件类型 / 角色 / 关键词）与多字段稳定排序引擎
-- 内存优化：复用结果数组与索引缓存，避免 UI 每次刷新产生大量临时表。

local _, NS = ...
NS = NS or {}

local Constants = NS.Constants
local SORT_FIELD = (Constants and Constants.SORT_FIELD) or {
    TIME = "time", CATEGORY = "category", ACTOR = "actor",
}

local QueryEngine = {}
QueryEngine.__index = QueryEngine

function QueryEngine.New()
    local self = setmetatable({}, QueryEngine)
    self._results = {}
    self._resultCount = 0
    return self
end

-- 懒生成并缓存单条记录的小写检索文本
local function getSearchBlob(rec)
    local blob = rec._searchBlob
    if not blob then
        blob = string.lower(
            (rec.actor or "") .. " " ..
            (rec.target or "") .. " " ..
            (rec.subType or "") .. " " ..
            (rec.summary or "") .. " " ..
            (rec.detail or "")
        )
        rec._searchBlob = blob
    end
    return blob
end

-- 将用户输入的 "H:M" / "HH:MM" / "HH:MM:SS" 规范化为 "HH:MM:SS"；无效输入返回 nil
function QueryEngine.NormalizeTimeInput(str, isEnd)
    if type(str) ~= "string" then
        return nil
    end
    local trimmed = string.match(str, "^%s*(.-)%s*$")
    if trimmed == "" then
        return nil
    end
    local h, m, s = string.match(trimmed, "^(%d%d?):(%d%d):(%d%d)$")
    if not h then
        h, m = string.match(trimmed, "^(%d%d?):(%d%d)$")
        if h then
            s = isEnd and "59" or "00"
        end
    end
    if not h then
        return nil
    end
    local hn, mn, sn = tonumber(h), tonumber(m), tonumber(s)
    if not hn or not mn or not sn then
        return nil
    end
    if hn < 0 or hn > 23 or mn < 0 or mn > 59 or sn < 0 or sn > 59 then
        return nil
    end
    return string.format("%02d:%02d:%02d", hn, mn, sn)
end

-- 判断记录是否满足过滤条件
-- filter = {
--   categories   = { COMBAT=true, ... },
--   actor        = "ALL"|"PLAYER"|name,
--   playerName   = "xxx",
--   search       = "keyword",
--   timeRangeSec = 0 | 600 | 1800 | 3600 ...,  -- 最近 N 秒
--   now          = unixTs,                     -- 可选，用于相对时间窗口基准
--   minTs        = unixTs,                     -- 可选，绝对起始时间戳
--   maxTs        = unixTs,                     -- 可选，绝对结束时间戳
--   timeStart    = "HH:MM" | "HH:MM:SS",       -- 可选，自定义起始时分(秒)
--   timeEnd      = "HH:MM" | "HH:MM:SS",       -- 可选，自定义结束时分(秒)
-- }
function QueryEngine.MatchesFilter(rec, filter)
    if not filter then
        return true
    end

    -- 1. 事件大类过滤
    if filter.categories and filter.categories[rec.category] == false then
        return false
    end

    -- 2. 角色过滤
    local actorFilter = filter.actor
    if actorFilter and actorFilter ~= "" and actorFilter ~= "ALL" then
        if actorFilter == "PLAYER" then
            if filter.playerName and rec.actor ~= filter.playerName then
                return false
            end
        elseif rec.actor ~= actorFilter then
            return false
        end
    end

    -- 3. 时间过滤（相对预设窗口 / 绝对时间戳 / 自定义时分秒区间）
    local rangeSec = tonumber(filter.timeRangeSec) or 0
    if rangeSec > 0 then
        local minTs = filter._computedMinTs
        if not minTs then
            local nowTs = filter.now or (_G and _G.time and _G.time()) or (os and os.time and os.time()) or 0
            minTs = nowTs - rangeSec
        end
        if (rec.ts or 0) < minTs then
            return false
        end
    end

    if filter.minTs and (rec.ts or 0) < filter.minTs then
        return false
    end
    if filter.maxTs and (rec.ts or 0) > filter.maxTs then
        return false
    end

    local startNorm = filter._normTimeStart
    if startNorm == nil and filter.timeStart and filter.timeStart ~= "" then
        startNorm = QueryEngine.NormalizeTimeInput(filter.timeStart, false)
    end
    local endNorm = filter._normTimeEnd
    if endNorm == nil and filter.timeEnd and filter.timeEnd ~= "" then
        endNorm = QueryEngine.NormalizeTimeInput(filter.timeEnd, true)
    end
    if startNorm or endNorm then
        local tStr = rec.timeStr
        if not tStr or tStr == "" then
            return false
        end
        if startNorm and endNorm then
            if startNorm <= endNorm then
                if tStr < startNorm or tStr > endNorm then
                    return false
                end
            else
                -- 跨午夜区间，例如 23:50 ~ 00:10
                if tStr < startNorm and tStr > endNorm then
                    return false
                end
            end
        elseif startNorm then
            if tStr < startNorm then
                return false
            end
        elseif endNorm then
            if tStr > endNorm then
                return false
            end
        end
    end

    -- 4. 关键词过滤（大小写不敏感，纯子串匹配 plain=true 防正则特殊字符异常）
    local search = filter.search
    if search and search ~= "" then
        local needle = filter._searchLower or string.lower(search)
        if not string.find(getSearchBlob(rec), needle, 1, true) then
            return false
        end
    end

    return true
end

-- 构造稳定排序比较器（平局时使用单调递增的 rec.id 保证排序确定性）
local function buildComparator(field, ascending)
    local asc = ascending and true or false
    if field == SORT_FIELD.CATEGORY then
        return function(a, b)
            local ca = a.category or ""
            local cb = b.category or ""
            if ca ~= cb then
                if asc then return ca < cb else return ca > cb end
            end
            if a.id ~= b.id then
                if asc then return a.id < b.id else return a.id > b.id end
            end
            return false
        end
    elseif field == SORT_FIELD.ACTOR then
        return function(a, b)
            local aa = a.actor or ""
            local ab = b.actor or ""
            if aa ~= ab then
                if asc then return aa < ab else return aa > ab end
            end
            if a.id ~= b.id then
                if asc then return a.id < b.id else return a.id > b.id end
            end
            return false
        end
    else
        -- 默认按时间排序（同秒内按 id 保持严格时序）
        return function(a, b)
            local ta = a.ts or 0
            local tb = b.ts or 0
            if ta ~= tb then
                if asc then return ta < tb else return ta > tb end
            end
            if a.id ~= b.id then
                if asc then return a.id < b.id else return a.id > b.id end
            end
            return false
        end
    end
end

-- 执行过滤与排序，返回复用的结果数组与条数
function QueryEngine:Execute(ringBuffer, filter, sortSpec)
    local results = self._results
    local prevCount = self._resultCount
    local n = 0

    -- 预处理小写关键词与时间过滤参数，避免在循环内重复计算
    if filter then
        if filter.search and filter.search ~= "" then
            filter._searchLower = string.lower(filter.search)
        else
            filter._searchLower = nil
        end

        local rangeSec = tonumber(filter.timeRangeSec) or 0
        if rangeSec > 0 then
            local nowTs = filter.now or (_G and _G.time and _G.time()) or (os and os.time and os.time()) or 0
            filter._computedMinTs = nowTs - rangeSec
        else
            filter._computedMinTs = nil
        end

        filter._normTimeStart = (filter.timeStart and filter.timeStart ~= "")
            and QueryEngine.NormalizeTimeInput(filter.timeStart, false) or false
        filter._normTimeEnd = (filter.timeEnd and filter.timeEnd ~= "")
            and QueryEngine.NormalizeTimeInput(filter.timeEnd, true) or false
    end

    ringBuffer:ForEach(function(rec)
        if QueryEngine.MatchesFilter(rec, filter) then
            n = n + 1
            results[n] = rec
        end
    end)

    -- 清理尾部残留引用，防止阻止已淘汰记录被 GC 回收
    for i = n + 1, prevCount do
        results[i] = nil
    end
    self._resultCount = n

    if n > 1 then
        local field = (sortSpec and sortSpec.field) or SORT_FIELD.TIME
        local ascending = (sortSpec and sortSpec.ascending) and true or false
        table.sort(results, buildComparator(field, ascending))
    end

    return results, n
end

function QueryEngine:GetLastResults()
    return self._results, self._resultCount
end

-- 收集当前缓冲区中出现过的去重角色列表（用于 UI 角色筛选下拉）
function QueryEngine.CollectActors(ringBuffer)
    local seen = {}
    local list = {}
    ringBuffer:ForEach(function(rec)
        local name = rec.actor
        if name and name ~= "" and not seen[name] then
            seen[name] = true
            list[#list + 1] = {
                name = name,
                classToken = rec.actorClass,
            }
        end
    end)
    table.sort(list, function(a, b)
        return a.name < b.name
    end)
    return list
end

NS.QueryEngine = QueryEngine
return QueryEngine
