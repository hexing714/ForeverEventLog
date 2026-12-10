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

-- 判断记录是否满足过滤条件
-- filter = { categories = { COMBAT=true, ... }, actor = "ALL"|"PLAYER"|name, playerName = "xxx", search = "keyword" }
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

    -- 3. 关键词过滤（大小写不敏感，纯子串匹配 plain=true 防正则特殊字符异常）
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

    -- 预处理小写关键词，避免在循环内重复 string.lower
    if filter and filter.search and filter.search ~= "" then
        filter._searchLower = string.lower(filter.search)
    elseif filter then
        filter._searchLower = nil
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
