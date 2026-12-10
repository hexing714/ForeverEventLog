# ForeverEventLog 详细设计文档

## 1. 目标与运行环境

**ForeverEventLog** 是面向《魔兽世界：无限》（WoW Forever，客户端版本 `1.60.1`，`Interface: 16001`）开发的轻量级事件记录与回溯插件。

### 1.1 魔兽世界无限服关键技术约束
- **现代 12.0 客户端内核**：无限服基于现代 12.0 引擎，旧版怀旧服兼容层（如 `UnitBuff` / `UnitDebuff`）已移除，必须使用 `C_UnitAuras` 与 `UNIT_AURA` 增量结构；UI 框体需显式混入 `BackdropTemplate`。
- **Secret Values（受限值）机制**：副本或战斗锁定期间，`UnitName`、`UnitGUID`、`CHAT_MSG_*`、`C_UnitAuras` 及 `COMBAT_LOG_EVENT_UNFILTERED` 的返回值可能为 Secret Value。直接对其进行字符串拼接、比较或表索引会触发 Lua 异常。因此插件必须在所有数据入口引入 `SecretGuard` 防护层，并对战斗采集做双轨降级。

---

## 2. 总体分层架构

为了实现 **高可测性**（核心逻辑可脱离游戏客户端运行单元测试）与 **低内存占用**，插件严格划分为四层：

1. **基础防护与存储层（纯 Lua 5.1）**
   - `Core/Constants.lua`：事件大类枚举、排序字段、日志级别、默认配置与递归合并。
   - `Core/SecretGuard.lua`：统一封装 `issecretvalue` / `canaccessvalue` / `C_Secrets.ShouldUnitIdentityBeSecret`，提供安全值转换与拦截统计。
   - `Core/RingBuffer.lua`：固定容量环形缓冲区 + 原地槽位表复用（对象池），写入 $O(1)$，满载覆盖零新表分配。
   - `Core/Logger.lua`：5 级诊断日志（`ERROR`/`WARN`/`INFO`/`DEBUG`/`TRACE`）+ 500 条环形诊断缓冲 + 聊天框按需输出 + 登出落盘。
2. **领域处理层（纯 Lua 5.1 + 轻量 WoW API 注入）**
   - `Core/RosterTracker.lua`：维护玩家与小队/团队成员的 `byUnit` / `byName` / `byGuid` 三维索引，支持跨服名称标准化（去除 `-服务器名`）及进离队差异检测。
   - `Core/ColorManager.lua`：事件大类语义色 + 角色职业色（优先 `RAID_CLASS_COLORS`）+ 未知职业的 DJB2 确定性哈希调色板。
   - `Core/QueryEngine.lua`：支持分类多选、角色筛选、纯子串防正则异常搜索与三列稳定排序（同值按单调递增 `id` 打破平局），并复用输出数组。
   - `Core/EventCollector.lua`：全事件采集与交易状态机，负责动态事件注册/注销与 `pcall` 异常隔离。
3. **视图交互层（WoW UI）**
   - `UI/MainFrame.lua`：可拖动暗色窗口、`ESC` 关闭、顶部开关/清空/角色切换/防抖搜索、分类着色切换栏、可排序表头、**固定 22 行虚拟滚动复用池**、悬停 Tooltip 详情与底部内存/状态栏。
   - `UI/MinimapButton.lua`：零第三方库依赖的小地图快捷按钮。
4. **生命周期与自检层**
   - `Init.lua`：`ADDON_LOADED` / `PLAYER_LOGIN` / `PLAYER_LOGOUT` 生命周期管理、`SavedVariables` 持久化与 `/fel` 斜杠命令路由。
   - `Core/SelfTest.lua`：内置游戏内 `/fel test` 单元测试自检套件。

---

## 3. 核心数据结构与内存优化策略

### 3.1 环形缓冲区与对象池复用（`Core/RingBuffer.lua`）
每条记录槽位采用扁平字段结构，避免多层嵌套表：
```lua
slot = {
    id          = 1024,          -- 单调递增序号（稳定排序平局键）
    ts          = 1700000123,    -- Unix 秒级时间戳
    timeStr     = "20:15:23",    -- 预格式化时间串
    category    = "BUFF",        -- 复用常量枚举字符串
    subType     = "AURA_GAIN",   -- 子类型
    actor       = "队友牧师",     -- 标准化短名
    actorClass  = "PRIEST",      -- 职业 Token（可选）
    actorGuid   = "Player-xxx",  -- 单位 GUID（可选）
    target      = "",            -- 目标名（可选）
    summary     = "获得增益: 奥术智慧",
    detail      = "party1",
    _searchBlob = nil,           -- 惰性生成的小写搜索串，槽位覆写时重置
}
```
- **内存上限可控**：默认容量 `2,000` 条（可通过 `/fel max 100~10000` 动态调整），达到上限后直接覆写 `_slots[idx]` 原表，避免 `table.remove(t, 1)` 的 $O(N)$ 搬移和大量短命 table 触发 GC 卡顿。
- **停录零开销**：关闭记录开关时，`EventCollector:SetEnabled(false)` 会对所有已注册事件调用 `UnregisterEvent` 并释放 `_auraCache`，后台 CPU 与内存增量归零。
- **UI 虚拟滚动与节流合批**：
  - 仅创建固定 `22` 行 `Button + FontString` 组件复用；
  - 窗口关闭时 `OnUpdate` 不执行；窗口打开时采用 `dirty` 脏标记 + `0.15s` 节流刷新，团战每秒产生大量事件也不会逐条触发排序和重绘。
  - `QueryEngine` 复用内部 `_results` 数组，每次查询后将尾部旧索引置 `nil`，既减少临时表分配又避免悬挂引用阻止 GC。
- **持久化防膨胀**：默认 `persistRecords = false`（仅保留配置和最近 200 条诊断日志），避免 `WTF` 下的 `SavedVariables` 体积失控拖慢进图加载。

---

## 4. 事件采集与状态机设计

| 事件大类 | 监听事件 | 采集与过滤规则 |
| :--- | :--- | :--- |
| **COMBAT（战斗）** | `PLAYER_REGEN_DISABLED/ENABLED`、`ENCOUNTER_START/END`、`PLAYER_DEAD`、`UNIT_COMBAT`、`UNIT_SPELLCAST_SUCCEEDED`、防御性 `COMBAT_LOG_EVENT_UNFILTERED` | 仅记录玩家与小队/团队成员；若 `CLEU` 受限或字段为 Secret Value，自动降级为安全事件或 `[受限数值]`，绝不报错 |
| **BUFF / DEBUFF** | `UNIT_AURA` | 使用现代 `C_UnitAuras` + `updateInfo` 增量更新；按 `auraCache[unit][auraInstanceID]` 轻量缓存，准确记录获得、层数变更与消失名称 |
| **TRADE（交易）** | `TRADE_SHOW`、`TRADE_PLAYER/TARGET_ITEM_CHANGED`、`TRADE_MONEY_CHANGED`、`TRADE_ACCEPT_UPDATE`、`UI_INFO_MESSAGE`、`TRADE_CLOSED` | 维护交易会话状态机，完整记录开启、双方物品、金银铜变化、双方确认、完成提示与关闭汇总 |
| **CHAT（对话）** | `SAY`、`YELL`、`PARTY*`、`RAID*`、`INSTANCE_CHAT*`、`WHISPER*`、`EMOTE` | `WHISPER*` 直接记录；其余频道严格校验发送者属于玩家或当前小队/团队成员；Secret 锁定消息安全跳过 |
| **GROUP / LOOT** | `GROUP_ROSTER_UPDATE`、`CHAT_MSG_LOOT`、`MAIL_SHOW/CLOSED/INBOX_UPDATE/SUCCESS` + `hooksecurefunc(TakeInboxItem/TakeInboxMoney/AutoLootMailItem)` | 自动比对成员快照输出进队/离队记录；拾取记录玩家/队伍拾取及从邮箱领取物品/金币（背包满等错误自动丢弃未成功领取） |

---

## 5. 日志诊断与测试策略

### 5.1 分级日志与可观测性
- 启动时自动探测客户端能力（`issecretvalue`、`C_UnitAuras`、`CombatLogGetCurrentEventInfo`）并记录到 `Logger`。
- 所有事件分发包裹在 `pcall` 中，捕获异常后记录错误计数与详情，防止单次异常中断整个事件流。
- 通过 `/fel diag` 查看实时缓冲区水位、内存占用、事件吞吐与 Secret 拦截计数；`/fel dump [N]` 查看最近诊断日志；登出时自动保存最近 200 条诊断日志至 `ForeverEventLogDB.lastDiagLogs`。

### 5.2 双轨测试体系
1. **离线自动化单元测试（`tests/`）**：基于 `tests/mock_wow_api.lua` 完整模拟 WoW Forever 16001 API 与 Secret Value 异常行为，覆盖 8 个测试套件（数据结构、日志、配色、Secret 防护、过滤排序、队伍追踪、事件采集集成、10,000 事件内存压测），通过 `lua tests/run_tests.lua` 一键运行。
2. **游戏内自检（`/fel test`）**：`Core/SelfTest.lua` 在魔兽世界无限服真实 Lua 5.1 沙盒内运行隔离验证，确认真实客户端行为与预期一致。
