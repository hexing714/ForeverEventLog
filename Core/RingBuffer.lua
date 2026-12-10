-- ForeverEventLog: Core/RingBuffer.lua
-- 固定容量环形缓冲区 + 原地对象池复用（核心内存优化数据结构）
-- 写入 O(1)，清理 O(N)（保留槽位或完全释放可选），满载覆盖零新 table 分配。

local _, NS = ...
NS = NS or {}

local RingBuffer = {}
RingBuffer.__index = RingBuffer

local DEFAULT_CAPACITY = 2000

function RingBuffer.New(capacity)
    local cap = tonumber(capacity) or DEFAULT_CAPACITY
    if cap < 1 then
        cap = 1
    else
        cap = math.floor(cap)
    end
    local self = setmetatable({}, RingBuffer)
    self._capacity = cap
    self._slots = {}     -- 槽位数组，原地复用 Record table
    self._head = 0       -- 最近写入的槽位索引 (1..capacity)
    self._count = 0      -- 当前有效记录数量 (0..capacity)
    self._nextId = 0     -- 单调递增事件序号，用于稳定排序打破平局
    self._evicted = 0    -- 累计覆盖淘汰数量
    return self
end

function RingBuffer:GetCapacity()
    return self._capacity
end

function RingBuffer:GetCount()
    return self._count
end

function RingBuffer:GetEvictedCount()
    return self._evicted
end

function RingBuffer:GetNextId()
    return self._nextId
end

-- 写入一条事件记录（原地复用槽位 table，避免产生垃圾对象）
-- recordFields: { ts, timeStr, category, subType, actor, actorClass, actorGuid, target, summary, detail }
function RingBuffer:Push(recordFields)
    self._nextId = self._nextId + 1
    local idx = (self._head % self._capacity) + 1
    self._head = idx

    if self._count < self._capacity then
        self._count = self._count + 1
    else
        self._evicted = self._evicted + 1
    end

    local slot = self._slots[idx]
    if not slot then
        slot = {}
        self._slots[idx] = slot
    end

    slot.id         = self._nextId
    slot.ts         = recordFields.ts or 0
    slot.timeStr    = recordFields.timeStr or "00:00:00"
    slot.category   = recordFields.category or "SYSTEM"
    slot.subType    = recordFields.subType or ""
    slot.actor      = recordFields.actor or "未知"
    slot.actorClass = recordFields.actorClass -- 可能为 nil
    slot.actorGuid  = recordFields.actorGuid  -- 可能为 nil
    slot.target     = recordFields.target or ""
    slot.summary    = recordFields.summary or ""
    slot.detail     = recordFields.detail or ""
    -- 预计算小写检索缓存（惰性清理，避免重复 string.lower）
    slot._searchBlob = nil

    return slot
end

-- 按逻辑顺序获取第 pos 条记录（1 = 最老，count = 最新）
function RingBuffer:GetAt(pos)
    if pos < 1 or pos > self._count then
        return nil
    end
    local oldestIdx = ((self._head - self._count) % self._capacity) + 1
    local realIdx = ((oldestIdx - 1 + (pos - 1)) % self._capacity) + 1
    return self._slots[realIdx]
end

-- 获取最新记录
function RingBuffer:GetLatest()
    if self._count == 0 then
        return nil
    end
    return self._slots[self._head]
end

-- 遍历全部有效记录（从最老到最新），不分配闭包以外的临时表
function RingBuffer:ForEach(fn)
    local count = self._count
    if count == 0 then
        return
    end
    local cap = self._capacity
    local oldestIdx = ((self._head - count) % cap) + 1
    for i = 0, count - 1 do
        local idx = ((oldestIdx - 1 + i) % cap) + 1
        local rec = self._slots[idx]
        if rec then
            if fn(rec, i + 1) == false then
                break
            end
        end
    end
end

-- 导出最近 limit 条记录的纯数据副本（用于 SavedVariables 持久化）
function RingBuffer:ExportSnapshot(limit)
    local out = {}
    local count = self._count
    if count == 0 then
        return out
    end
    local n = (limit and limit < count) and limit or count
    local startPos = count - n + 1
    for pos = startPos, count do
        local r = self:GetAt(pos)
        if r then
            out[#out + 1] = {
                ts         = r.ts,
                timeStr    = r.timeStr,
                category   = r.category,
                subType    = r.subType,
                actor      = r.actor,
                actorClass = r.actorClass,
                target     = r.target,
                summary    = r.summary,
                detail     = r.detail,
            }
        end
    end
    return out
end

-- 从 SavedVariables 快照恢复记录
function RingBuffer:ImportSnapshot(list)
    if type(list) ~= "table" then
        return 0
    end
    local imported = 0
    for i = 1, #list do
        local item = list[i]
        if type(item) == "table" and item.category then
            self:Push(item)
            imported = imported + 1
        end
    end
    return imported
end

-- 调整容量（保留最新的 min(count, newCapacity) 条记录）
function RingBuffer:Resize(newCapacity)
    local cap = tonumber(newCapacity)
    if not cap or cap < 1 then
        return false
    end
    cap = math.floor(cap)
    if cap == self._capacity then
        return true
    end
    local snapshot = self:ExportSnapshot(cap)
    self._capacity = cap
    self._slots = {}
    self._head = 0
    self._count = 0
    self:ImportSnapshot(snapshot)
    return true
end

-- 清空记录：releaseMemory=true 时彻底释放槽位引用供 Lua GC 回收
function RingBuffer:Clear(releaseMemory)
    if releaseMemory then
        for i = 1, #self._slots do
            self._slots[i] = nil
        end
    else
        -- 保留槽位 table 外壳但清除字符串引用，平衡内存与下次写入零分配
        for i = 1, #self._slots do
            local s = self._slots[i]
            if s then
                s.timeStr = nil
                s.subType = nil
                s.actor = nil
                s.actorClass = nil
                s.actorGuid = nil
                s.target = nil
                s.summary = nil
                s.detail = nil
                s._searchBlob = nil
            end
        end
    end
    self._head = 0
    self._count = 0
end

NS.RingBuffer = RingBuffer
return RingBuffer
