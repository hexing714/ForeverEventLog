# ForeverEventLog — 魔兽世界无限服事件记录插件

面向《魔兽世界：无限》（WoW Forever `1.60.1` / `Interface: 16001`）的轻量事件记录与回溯插件。持续记录玩家本人及同小队/同团队成员的 **战斗、增益（Buff）、减益（Debuff）、交易、对话、队伍变动与拾取** 事件，提供带过滤、排序、双维度配色与低内存虚拟滚动的独立查看窗口。

---

## 1. 安装指南

### 1.1 手动安装（推荐）
1. 下载并解压 `ForeverEventLog-v1.0.0.zip`，得到 `ForeverEventLog` 文件夹。
2. 打开魔兽世界无限服插件目录（**注意是 `_forever_`，不是 `_retail_` 或 `_classic_era_`**：可在战网客户端选择《魔兽世界：无限》→ 点击「开始游戏」旁的齿轮图标 →「在资源管理器中显示」）：
   - **Windows 默认路径**：`C:\Program Files (x86)\World of Warcraft\_forever_\Interface\AddOns\`
   - **macOS 默认路径**：`/Applications/World of Warcraft/_forever_/Interface/AddOns/`
3. 将 `ForeverEventLog` 整个文件夹复制到上述 `AddOns` 目录下，确认最终路径结构为：
   ```text
   World of Warcraft/_forever_/Interface/AddOns/ForeverEventLog/ForeverEventLog.toc
   ```
   > **常见错误排查**：切勿多嵌套一层目录（如 `AddOns/ForeverEventLog/ForeverEventLog/ForeverEventLog.toc`），否则客户端无法识别插件。
4. **完全重启游戏客户端**（新增插件目录时 `/reload` 无法扫描），在角色选择界面左下角「插件」中确认已勾选 `ForeverEventLog`。

> 注：压缩包内附带的 `tests/`、`DESIGN.md`、`README.md` 不会被 `.toc` 加载进游戏内存，可直接保留，也可按需删除。

---

## 2. 使用说明

### 2.1 打开窗口与快捷入口
- 在聊天框输入 `/fel` 或 `/eventlog` 打开/关闭主窗口（按 `ESC` 也可关闭）。
- 小地图左下角提供 `EL` 快捷按钮：
  - **左键**：打开/关闭事件查看窗口
  - **右键**：快速开启/暂停事件记录
  - **按住左键拖动**：自由调整按钮位置

### 2.2 窗口功能一览
- **记录开关**：左上角 `● 记录中` / `■ 已暂停` 按钮。暂停时插件会自动注销所有高频事件监听，做到零后台开销。
- **清空记录**：点击 `清空记录`（带二次确认弹窗），立即清除历史事件。
- **多维过滤（Filter）**：
  - **事件类型栏**：点击 `战斗`、`增益`、`减益`、`交易`、`对话`、`队伍`、`拾取`（含邮箱领取物品/金币）、`系统` 独立开关，支持 `全选` / `全清`。
  - **时间过滤栏**：提供 `全部` / `前5分` / `前10分` / `前30分` / `前1小时` / `前3小时` 快捷预设，同时支持输入自定义时间段（`HH:MM` 或 `HH:MM:SS`）。
  - **角色筛选**：点击 `角色: 全部` 在 `全部` → `仅自己` → `各队友角色名` 之间切换。
  - **关键词搜索**：在搜索框输入法术名、物品名、角色名或对话内容（200ms 防抖实时筛选，支持特殊字符）。
- **多列排序（Sort）**：点击表头 `时间`、`类型`、`角色` 切换排序字段与升序（`▲`）/ 降序（`▼`），默认按时间降序（最新事件置顶）。
- **颜色区分**：
  - 8 种事件大类采用独立语义色（战斗红、增益绿、减益紫、交易金、对话蓝、队伍青、拾取史诗紫、系统灰）。
  - 不同角色优先使用职业色，若无法获取职业则按角色名稳定分配高对比度调色板颜色。
- **详情悬停**：鼠标移至任意事件行即可通过 Tooltip 查看完整子类型、目标与详情文本。

### 2.3 斜杠命令大全

| 命令 | 说明 |
| :--- | :--- |
| `/fel` 或 `/fel show` | 打开 / 关闭主窗口 |
| `/fel start` / `/fel stop` | 开启 / 暂停事件记录 |
| `/fel toggle` | 切换记录开关状态 |
| `/fel clear` | 清空历史事件记录 |
| `/fel clear gc` | 清空历史事件并彻底释放槽位引用供 GC 回收 |
| `/fel max <200-100000>` | 调整环形缓冲区最大条数（默认 `2000`，也可在主窗口点击「设置」修改） |
| `/fel diag` | 输出诊断摘要（缓冲区、内存占用、事件吞吐、Secret 拦截数） |
| `/fel dump [N]` | 在聊天框打印最近 `N` 条诊断日志（默认 `20`） |
| `/fel loglevel <level>` | 设置日志级别：`error` / `warn` / `info` / `debug` / `trace` |
| `/fel logchat on\|off` | 开启或关闭聊天框实时诊断日志打印 |
| `/fel test` | 在游戏内运行内置核心单元测试自检 |
| `/fel help` | 查看命令帮助 |

---

## 3. 调试与问题排查

### 3.1 游戏内实时排查
1. 开启详细日志并输出到聊天框：
   ```text
   /fel loglevel debug
   /fel logchat on
   ```
2. 复现问题后执行 `/fel diag` 查看异常捕获计数（`捕获异常`）、`CLEU注册` 状态以及 `Secret防护拦截` 计数。
3. 建议搭配 **BugSack + BugGrabber** 插件捕获任何未预期 Lua 堆栈。

### 3.2 离线日志分析
每次正常登出（或 `/reload`）时，插件会自动将最近 200 条诊断日志写入账号存档文件：
```text
World of Warcraft/_forever_/WTF/Account/<你的账号>/SavedVariables/ForeverEventLog.lua
```
打开该文件查找 `lastDiagLogs` 字段，即可离线查看完整时间戳、模块名与错误详情。

### 3.3 关于无限服 Secret Values（受限值）
魔兽世界无限服采用现代 12.0 引擎，在部分副本战斗锁定阶段，暴雪 API 会将伤害数值、聊天内容或单位身份标记为 Secret Value。本插件内置 `SecretGuard` 防护层，遇到受限值会自动降级为安全事件或 `[受限数值]`，不会引起插件报错。

---

## 4. 运行测试（单元测试与压测）

### 4.1 方式一：本地命令行运行完整单元测试套件（推荐）
需本机安装任意 Lua 解释器（`lua` 5.1/5.3/5.4 或 `luajit`），在 `ForeverEventLog` 目录下执行：
```bash
lua tests/run_tests.lua
# 或使用 LuaJIT
luajit tests/run_tests.lua
```
测试覆盖 9 个套件：
- `RingBuffer`（环形覆盖、原地槽位复用、导入导出、扩容缩容、清理）
- `Logger`（级别过滤、环形日志、格式容错）
- `ColorManager`（分类配色唯一性、职业色、哈希稳定性）
- `SecretGuard`（模拟 12.0 Secret Value 拦截与零异常）
- `QueryEngine`（多维组合过滤、特殊字符搜索、三列稳定排序、数组复用）
- `RosterTracker`（单人/小队/团队、跨服名、进离队差异、Secret 身份跳过）
- `EventCollector`（开关注销、战斗与 CLEU 降级、Aura 增量与消失缓存、交易完整状态机、对话过滤、拾取）
- `MemoryAndPerf`（10,000 事件写入 2,000 容量缓冲区的内存收敛压测）
- `InGameSelfTest`（内置自检验证）

### 4.2 方式二：游戏内一键自检
进入魔兽世界无限服后，在聊天框输入：
```text
/fel test
```
插件将在隔离实例中执行核心模块自检并报告通过/失败数，不影响当前已记录的游戏事件。
