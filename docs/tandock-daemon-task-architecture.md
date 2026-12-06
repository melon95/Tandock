# Tandock 下一代架构设计：待办驱动工作台 + 本地 Daemon + 插件化多 Agent 协作

> 状态：设计定稿（v0.2，已完成对抗性评审与边界收敛）  
> 适用范围：基于现有 `macos/` Swift 6 工程演进，引入本地守护进程 `tandockd`、常驻 Bun 插件运行时、声明式 Workflow 编排引擎，以及「左侧项目 + 首页待办」独立工作台界面。

---

## 1. 背景与核心目标

当前多 Agent 工具（如 Paseo、T3 Code）已验证了“本地 Daemon + 统一事件流 + ACP/Adapter 适配多 CLI”的可行性，但普遍以**会话/聊天列表（Session-first）**为入口，任务增多后容易失控。同时，重度使用多 Agent 时的核心痛点集中在：**跨 CLI 协作交接困难、缺乏真实执行证据（Proof）、客户端关闭即断流、新增 CLI 耦合主程序发版**。

本方案确立四个核心设计原则：

1. **Task-first（待办驱动）**：首页是清爽的待办列表，左侧是项目列表；每条待办是一个完整的任务容器（绑定 Worktree、多阶段会话、产物、Diff、验证证据与最终 Commit）。
2. **Swift 本地 Daemon（`tandockd`）**：复用现有 `TandockCore` 资产，将调度、状态机、SQLite 写入和 Agent 进程管理下沉至无头守护进程；UI 退出不中断任务，未来可扩展 Web/移动端客户端。
3. **统一 UI + 常驻 Bun 插件运行时**：前端只消费一套标准事件流（并支持透传 CLI 专属 `custom_actions`）；Swift `tandockd` 统一托管 **1 个常驻 Bun Plugin Runtime** 承接 **ACP 原生** 与 **CLI Adapter**，同时保留 **PTY 兜底**；新增或升级 CLI 只需更新插件包，无需重新编译主程序。
4. **声明式多 Agent Workflow**：不写死固定角色，将多 Agent 协作抽象为通用的 `Workflow / Step` 编排引擎；既支持事前选模板（单步直出、三段式等），也支持运行中/完成后**动态追加 Step**，通过按需 Worktree + 产物交接协作。

---

## 2. 系统总体架构与工程拆分

### 2.1 分层拓扑

```mermaid
flowchart TB
    subgraph Clients["客户端层（薄 UI / 状态订阅）"]
        App["TandockApp (SwiftUI / AppKit)\n左侧项目 + 首页待办 + 统一阶段视图"]
        CLI["tandock CLI / tandock-mcp"]
        Future["[未来可选] Web / 移动端"]
    end

    subgraph Daemon["本地守护进程：tandockd (Swift)"]
        IPC["IPC / WebSocket Server\n(Unix Socket + V2 可选 WS)"]
        Orch["Task & Workflow Orchestrator\n(待办状态机 / 动态 Step 流转 / 产物交接)"]
        Git["Worktree & Proof Manager\n(按需 Git 隔离 / Diff 风险标记 / 验证铁证)"]
        DB["SQLite Single Writer\n(Tasks / Steps / Artifacts / Events)"]
        Bridge["Runtime Supervisor & PTY\n(托管常驻 Bun Runtime + 无头 PTY 兜底)"]
    end

    subgraph BunRuntime["常驻 Bun Plugin Runtime（单进程托管）"]
        ACP["通用 ACP Client (TS 生态)"]
        Adapters["CLI Adapter Loader\n(codex / claude-code / gemini / 自定义)"]
    end

    App <--> IPC
    CLI <--> IPC
    Future -.-> IPC
    IPC <--> Orch
    Orch <--> Git
    Orch <--> DB
    Orch <--> Bridge
    Bridge <--> BunRuntime
    ACP <--> Adapters
```

### 2.2 基于现有 `macos/Package.swift` 的 Target 演进

为保证 `tandockd` 纯无头运行（不拉起 AppKit 窗口服务），建议对现有 SwiftPM 结构做小幅解耦：

| Target | 职责 | 依赖关系 |
|---|---|---|
| `TandockEngine`（新建/拆分） | 纯 Foundation/POSIX 无头核心：SQLite、Task/Workflow 状态机、Git/Worktree、Bun Runtime 托管桥、IPC 协议模型 | `CSQLite`, `TOMLKit`（**零 AppKit / SwiftTerm UI 依赖**） |
| `TandockCore`（保留并精简） | 面向 macOS 客户端的桥接与现有兼容服务（逐步迁移无头能力至 `TandockEngine`） | `TandockEngine`, `SwiftTerm` |
| `TandockDaemon`（新建，`tandockd`） | 本地守护进程入口：监听 Unix Socket、托管唯一常驻 Bun Plugin Runtime、SQLite 唯一写者 | `TandockEngine` |
| `PluginRuntime`（新建，Bun/TS） | 常驻插件宿主进程：统一实现通用 ACP Client 与各 CLI Adapter 加载，通过极简内部 JSON-RPC 与 `tandockd` 通信 | Bun（正式分发可用 `bun build --compile` 随包签名） |
| `TandockApp` | 原生桌面客户端：左侧项目栏、首页待办工作台、统一阶段对话流、Diff/Proof 面板、SwiftTerm 兜底视图 | `TandockCore`, `TandockEditorSupport`, `SwiftTerm`, `Sparkle` |
| `TandockCLI` / `TandockMCP` | 通过 Unix Socket 连接 `tandockd`（不再直接多进程写 SQLite） | `TandockEngine` |

### 2.3 `tandockd` 生命周期管理

- **安装位置**：打包在 `Tandock.app/Contents/Helpers/tandockd`（与现有 `tandock-mcp`、`tandock-notify` 一致）。
- **运行时目录**：`~/Library/Application Support/Tandock/run/`
  - `tandockd.sock`：本机主 IPC Unix Domain Socket（权限 `0600`）
  - `tandockd.pid`：进程号与版本号元数据
- **启动与重连**：
  - `TandockApp` 启动时先尝试连接 `tandockd.sock` 并调用 `daemon.ping` 校验协议版本；
  - 若未运行，自动以 detached 后台进程拉起 `tandockd`；
  - 若 `tandockd` 版本落后于客户端且当前无运行中阶段，自动优雅重启升级；若有运行中任务，在 UI 顶部提示“待空闲后重启更新守护进程”。

---

## 3. 数据模型设计（平滑兼容现有 `project_todos`）

现有数据库已有 `project_todos` 表（见 `TodoRepository.swift`）。采用**向后兼容扩展 + 新增编排表**的策略，不破坏已有待办数据。

### 3.1 核心实体关系

```mermaid
erDiagram
    PROJECTS ||--o{ PROJECT_TODOS : owns
    PROJECT_TODOS ||--o{ TASK_STEPS : has
    PROJECT_TODOS ||--o{ TASK_ARTIFACTS : produces
    TASK_STEPS ||--o{ STEP_EVENTS : emits
    WORKFLOWS ||--o{ PROJECT_TODOS : initializes
```

### 3.2 表结构定义

#### 1. `project_todos`（扩展现有表）
保留原有字段（`id`, `project_id`, `title`, `status`, `sort_order`, `started_at`, `done_at`, `created_at`, `updated_at`），新增：
- `description TEXT NOT NULL DEFAULT ''`：详细需求说明
- `workflow_id TEXT`：初始化该待办所用的 Workflow ID（为空表示默认单步直出）
- `worktree_path TEXT`：隔离工作区路径（**按需创建**：单任务串行默认直接在主目录跑，并行写任务或显式勾选时再创建）
- `branch_name TEXT`：任务分支名（如 `tandock/task-a1b2`）
- `base_commit TEXT`：任务启动时的基准 Commit SHA
- `final_commit TEXT`：任务验收合并后的 Commit SHA
- `attention_state TEXT NOT NULL DEFAULT 'none'`：`none` | `approval_needed` | `gate_waiting` | `review_ready` | `failed`

> 注：前端首页分组逻辑基于 `status` + `attention_state` 自动归类为：**待开始 / 进行中 / 待处理（需审批、卡点确认或待验收） / 已完成**。

#### 2. `task_steps`（通用工作流步骤表）
每条待办包含 1..N 个有序步骤，**不写死业务角色**，且支持运行中或完成后动态追加（Append）：
- `id TEXT PRIMARY KEY`
- `todo_id TEXT NOT NULL`（外键 → `project_todos.id`）
- `step_index INTEGER NOT NULL`（顺序：0, 1, 2...）
- `name TEXT NOT NULL`（任意自定义名称，如「规划」「实现」「安全审计」「补单测」）
- `plugin_id TEXT NOT NULL`（如 `codex`、`claude-code`、`gemini`）
- `model_id TEXT`（可选，覆盖插件默认模型）
- `execution_mode TEXT NOT NULL`：`read_only` | `workspace_write` | `full_access` | `pty_native`
- `prompt_template TEXT NOT NULL DEFAULT ''`（支持引用 `{{task.title}}`、`{{prev.artifact}}`、`{{git.diff}}` 等变量）
- `output_artifact TEXT`（可选，约定产出的产物名，如 `plan.md`、`review.md`）
- `gate_after INTEGER NOT NULL DEFAULT 0`（步骤完成后是否暂停等待人工批准）
- `status TEXT NOT NULL`：`pending` | `running` | `waiting_approval` | `waiting_gate` | `passed` | `changes_requested` | `failed` | `skipped`
- `provider_session_id TEXT`（底层 CLI 的 session ID，用于返工时 resume）
- `attempt_count INTEGER NOT NULL DEFAULT 0`
- `max_attempts INTEGER NOT NULL DEFAULT 2`
- `started_at INTEGER`, `finished_at INTEGER`

#### 3. `task_artifacts`（任务产物表）
**关键约束**：产物文件存放在 `~/Library/Application Support/Tandock/tasks/<todo_id>/` 下，**不写入用户 Git 仓库**，避免污染 `git status` 和 `git diff`。
- `id TEXT PRIMARY KEY`
- `todo_id TEXT NOT NULL`
- `step_id TEXT`
- `name TEXT NOT NULL`（自由命名，如 `plan.md`、`review.md`、`proof.json`、`diff_summary.json`）
- `version INTEGER NOT NULL DEFAULT 1`
- `file_path TEXT NOT NULL`（或轻量 JSON 内联存储 `content_text`）
- `created_at INTEGER NOT NULL`

#### 4. `step_events`（统一事件流表）
持久化每个步骤的标准化事件，支持客户端随时关闭重连、完整回放：
- `seq INTEGER PRIMARY KEY AUTOINCREMENT`
- `todo_id TEXT NOT NULL`
- `step_id TEXT NOT NULL`
- `event_type TEXT NOT NULL`（见第 4.3 节统一事件模型）
- `payload_json TEXT NOT NULL`
- `created_at INTEGER NOT NULL`

---

## 4. 本地 Daemon IPC 协议（`tandockd` ⟷ 客户端）

### 4.1 传输与编码
- **本机客户端**：JSON-RPC 2.0 over Unix Domain Socket（换行分隔 JSON / NDJSON，低延迟、无端口冲突）。
- **可选远程/Web 客户端**：`Network.framework`（`NWListener` + `NWProtocolWebSocket`）监听 `127.0.0.1:<port>`，默认关闭，开启时强制 Bearer Token 鉴权。

### 4.2 核心 RPC 方法

| 命名空间 | 方法名 | 说明 |
|---|---|---|
| `daemon` | `daemon.ping` / `daemon.status` | 心跳、协议版本、运行中任务数 |
| `project` | `project.list` / `project.add` / `project.remove` | 项目列表及各项目待处理计数 |
| `task` | `task.list` / `task.get` / `task.create` / `task.update` | 待办 CRUD（支持按项目/状态过滤） |
| `task` | `task.start` / `task.pause` / `task.cancel` / `task.complete` | 驱动任务流水线生命周期 |
| `task` | `task.diff` / `task.proof` | 获取当前 Worktree 实时 Diff（含高风险标记）与 Proof 证据 |
| `step` | `step.append` / `step.approveGate` / `step.rerun` | 动态追加新步骤、批准当前步骤卡点（支持带回编辑后产物）、按反馈重跑指定步骤 |
| `step` | `step.sendMessage` / `step.interrupt` / `step.invokeAction` | 人工中途纠偏、打断执行、调用插件声明的专属扩展动作（如 `/compact`） |
| `step` | `step.switchPlugin` | 当前步骤切换其他 CLI 插件接力，或一键切到 PTY 兜底 |
| `workflow` | `workflow.list` / `workflow.save` | 读取或保存全局/项目级声明式 Workflow 定义 |
| `approval` | `approval.respond` | 响应 Agent 发出的工具执行/命令审批（`allow_once` / `allow_session` / `deny`） |
| `plugin` | `plugin.list` / `plugin.reload` / `plugin.healthCheck` | 列出已安装 CLI 插件、热重载插件目录、探测本机 CLI 登录/可用状态 |
| `events` | `events.subscribe` / `events.replay` | 订阅全局或指定 `todo_id` 的增量事件（支持 `after_seq` 断点续传） |

### 4.3 统一前端事件模型（UI 只认这一套）

无论底层是 GPT/Codex、Claude Code、Gemini 还是任何未来新 CLI，插件和 `tandockd` 都将其归一化为以下标准事件：

```jsonc
// 1. 文本流 / 思考流
{ "type": "text.delta", "delta": "正在分析鉴权模块..." }
{ "type": "thinking.delta", "delta": "需要先检查 Token 刷新逻辑..." }

// 2. 工具调用与结果（统一渲染为可折叠卡片 + 内联 Diff）
{ "type": "tool.call", "call_id": "c1", "name": "edit_file", "summary": "修改 AuthService.swift", "input": { ... } }
{ "type": "tool.result", "call_id": "c1", "ok": true, "summary": "+24 -6", "diff": "..." }

// 3. 权限审批（联动首页「待处理」红点与系统通知）
{ "type": "approval.request", "approval_id": "a1", "title": "执行测试命令", "command": "swift test", "risk": "medium" }

// 4. 阶段状态与产物更新
{ "type": "stage.status", "status": "waiting_gate", "message": "规划完成，等待确认 plan.md" }
{ "type": "artifact.updated", "kind": "plan_md", "version": 1 }

// 5. Proof 铁证（自动捕获测试/构建命令结果）
{ "type": "proof.recorded", "kind": "command", "command": "swift test", "exit_code": 0, "duration_ms": 4200, "excerpt": "Executed 84 tests, 0 failures" }

// 6. 用量统计
{ "type": "usage.updated", "input_tokens": 12400, "output_tokens": 3100, "cost_usd": 0.08 }

// 7. PTY 兜底流（当插件降级或纯 TUI 模式时）
{ "type": "pty.output", "data_base64": "..." }
```

---

## 5. CLI 插件体系规范（新增 CLI 仅更新插件）

### 5.1 目录结构

插件统一存放在：
`~/Library/Application Support/Tandock/plugins/<plugin-id>/`
（应用内置默认插件放在 `Tandock.app/Contents/Resources/BuiltinPlugins/`，用户目录同名插件优先覆盖内置版本，实现**无需发版即可单独更新插件**。）

```text
plugins/
├── codex/
│   ├── plugin.json
│   └── adapter.ts           # Level 2: Bun 直跑 TypeScript 适配脚本（可选）
├── claude-code/
│   ├── plugin.json
│   └── adapter.ts
├── gemini/
│   ├── plugin.json          # Level 1: 原生 ACP，零代码接入
└── custom-tui-cli/
    └── plugin.json          # Level 3: 纯 PTY 兜底
```

> **运行时策略（常驻 Bun Plugin Runtime）**：`tandockd` 统一拉起并托管 **1 个常驻 Bun Runtime 进程**，由它集中加载通用 ACP Client（复用 TS 生态）与各插件的 `adapter.ts`，避免为每个待办重复拉起多个 Bun 进程、也避免 Swift/TS 双端重复造 ACP 轮子。正式随 `Tandock.app` 分发的官方内置运行时与核心插件可用 `bun build --compile` 编成单文件二进制随主程序统一签名。

### 5.2 插件能力扩展与安全边界

- **CLI 专属能力透传（`custom_actions`）**：插件可在 `plugin.json` 中声明专属动作（如切换推理强度、`compact`、模型选择器），统一 UI 工具栏动态渲染，避免“最大公约数 UI”阉割原生强能力；单个 Step 也可直接选择 `pty_native` 模式以原生终端执行。
- **插件源安全**：V1 一键安装/更新仅限官方签名插件索引并强制 **SHA-256 校验**；本地自定义插件需用户手动放入插件目录并在设置页显式启用。

### 5.2 三层接入机制

| 层级 | `transport.type` | 适用 CLI | 维护成本 | UI 体验 |
|---|---|---|---|---|
| **Level 1: 原生 ACP** | `"acp"` | 原生支持 Agent Client Protocol 的 CLI | 极低（仅维护 `plugin.json`） | 完全统一结构化 UI |
| **Level 2: 外部 Adapter** | `"adapter_stdio"` | 有结构化流/SDK 但非 ACP 的 CLI（如 Claude `stream-json`、Codex `app-server`、Pi RPC） | 低（独立小脚本/二进制，语言不限） | 完全统一结构化 UI |
| **Level 3: PTY 兜底** | `"pty"` | 纯交互式 TUI、无结构化接口，或 Adapter 临时失效时 | 极低（仅声明命令） | 内嵌 SwiftTerm 真实终端 |

### 5.3 `plugin.json` 清单规范

**示例 A：Level 1 原生 ACP 插件（零代码）**
```json
{
  "schema_version": 1,
  "id": "gemini",
  "name": "Gemini CLI",
  "version": "1.0.0",
  "icon": "gemini.svg",
  "default_roles": ["verify", "review", "plan"],
  "detect": {
    "binary": "gemini",
    "version_args": ["--version"]
  },
  "transport": {
    "type": "acp",
    "command": ["gemini", "--acp"]
  },
  "capabilities": {
    "read_only_mode": true,
    "resume_session": true,
    "mid_run_steer": true,
    "pty_fallback": {
      "command": ["gemini"]
    }
  }
}
```

**示例 B：Level 2 外部 Adapter 插件（如 Claude Code / Codex）**
```json
{
  "schema_version": 1,
  "id": "claude-code",
  "name": "Claude Code",
  "version": "1.0.0",
  "icon": "claude.svg",
  "default_roles": ["implement", "plan"],
  "detect": {
    "binary": "claude",
    "version_args": ["--version"]
  },
  "transport": {
    "type": "adapter_stdio",
    "command": ["bun", "run", "./adapter.ts"]
  },
  "capabilities": {
    "read_only_mode": true,
    "resume_session": true,
    "mid_run_steer": true,
    "pty_fallback": {
      "command": ["claude"]
    }
  }
}
```

### 5.4 Adapter 子进程协议（stdio JSON-RPC 2.0）

`tandockd` 通过 `stdin` 下发命令，Adapter 通过 `stdout` 推送标准事件（`stderr` 归档为插件诊断日志）：

- **Host → Adapter（请求）**：
  - `adapter.init`：握手，返回支持的模型列表与能力
  - `session.start`：`{ cwd, mode: "read_only" | "workspace_write", model, prompt, env }` → 返回 `{ provider_session_id }`
  - `session.resume`：`{ provider_session_id, cwd, prompt }`
  - `turn.send`：`{ provider_session_id, prompt }`（用于中途纠偏或追加指令）
  - `turn.interrupt`：`{ provider_session_id }`
  - `approval.reply`：`{ approval_id, decision }`
  - `adapter.shutdown`：清理子进程退出
- **Adapter → Host（通知）**：
  - `event.emit`：直接发送第 4.3 节定义的统一事件对象。
  - `turn.completed`：`{ provider_session_id, exit_status, summary }`

**故障降级**：若 Adapter 进程异常崩溃或版本不兼容，`tandockd` 标记该阶段为 `failed` 并附带诊断日志，UI 上提供「重试」与「切到 PTY 兜底终端继续」两个按钮，保证工作流永不卡死。

### 5.5 插件分发、体检与热更新

- **Pre-flight Health Check**：插件实现 `adapter.healthCheck`（探测二进制路径、版本、登录态、可用模型）。任务启动前 `tandockd` 预检整条流水线涉及的所有 CLI，未登录时提供一键在终端打开对应登录命令的入口。
- **独立插件索引（Registry）**：官方插件维护在独立 Git 仓库 + `registry.json`，在「设置 → 插件」支持一键安装、检查更新与回滚，更新后调用 `plugin.reload` 热生效，主程序零发版。

---

## 6. 声明式 Workflow 编排引擎与验收闭环

不将“规划 / 实现 / 审查”写死在引擎中，而是抽象为通用的 **声明式 Workflow（工作流）**。事前选模板与事后动态追加步骤共用同一套 `task_steps` 模型。

### 6.1 Workflow 定义与存放位置

- **全局工作流**：`~/Library/Application Support/Tandock/workflows/*.json`（或 `.yaml`）
- **项目级工作流**：`<repo>/.tandock/workflows/*.json`（自动覆盖同名全局模板）

**示例：一个“三段式跨 CLI 协作”只是众多 Workflow 配置之一**
```json
{
  "id": "plan-code-review",
  "name": "GPT 规划 → Claude 实现 → Gemini 检验",
  "steps": [
    {
      "name": "方案规划",
      "plugin": "codex",
      "mode": "read_only",
      "output_artifact": "plan.md",
      "gate_after": true,
      "prompt_template": "为任务《{{task.title}}》制定实现方案与验收标准：\n{{task.description}}"
    },
    {
      "name": "代码实现",
      "plugin": "claude-code",
      "mode": "workspace_write",
      "prompt_template": "严格按以下方案实现并自测：\n{{artifact.plan.md}}"
    },
    {
      "name": "检验与审查",
      "plugin": "gemini",
      "mode": "read_only",
      "output_artifact": "review.md",
      "prompt_template": "对照验收标准审查当前 diff 并运行测试：\n{{artifact.plan.md}}\n\nDiff:\n{{git.diff}}"
    }
  ]
}
```

### 6.2 灵活协作方式（事前模板 + 事后动态追加）

- **默认极简体验**：新建待办默认仅包含 1 个 Step（单 Agent 直出），敲完标题回车即跑，零额外操作摩擦。
- **事前选 Workflow**：复杂需求可在新建时任选已有 Workflow（三段式、写功能+补单测、安全审计流等）。
- **事后动态追加（Step Append）**：任意任务运行中或完成后，可直接在详情页点「+ 追加步骤」——例如单 Agent 写完后临时加一步「Gemini 审查」或「Codex 写回归测试」，引擎自动把当前 `git diff` 与已有产物注入新步骤。
- **只读保护与产物交接**：只读 Step 结束时由 `tandockd` 校验 `git status`，防止模型越权改文件；各步骤只传递精炼产物与真实 Git 状态，不透传前序冗长聊天记录。
- **半自动返工（V1）→ 有限自动回环（V2）**：V1 在审查步骤产出结构化结论与 **Proof 铁证** 后停在首页「待处理」，用户一键点「按此反馈返工」即可 resume 上一步实现会话；V2 再开放按规则自动打回（硬上限 ≤2 次）。

### 6.3 工程护栏与环境一致性

- **按需 Git Worktree + 初始化钩子**：单任务串行默认在主目录运行，仅在并行写任务或显式开启隔离时创建 Worktree（避免重型 `.build` / `node_modules` 爆盘）；项目级 `worktree_setup` 支持软链 `.env.local` 等未跟踪文件与可选初始化命令，并在待办 `Done` 后提示一键清理。
- **跨 CLI 统一规范注入**：`tandockd` 组装步骤上下文时自动注入项目统一的规范文件（如 `AGENTS.md` / `CLAUDE.md`），避免不同 CLI 按不同规则各自为政。
- **步骤熔断护栏（Guardrails）**：每个步骤可配置 `max_duration_minutes`（默认 15 分钟）与最大工具调用/预算阈值，超限自动暂停并推送至首页「待处理」，防止后台无人值守死循环烧 Token。

---

## 7. 界面信息架构（独立待办工作台）

界面采用经典三区结构，首页默认聚焦“任务列表”而非“终端黑框”：

```text
┌───────────────────┬────────────────────────────────────────────────────┐
│  全局视图          │  [项目 A]  待办列表            [+ 新建待办 ⌘N]     │
│  • 全部待办   (12) │────────────────────────────────────────────────────│
│  • 待处理     (2)  │  ▼ 待处理 (2)                                      │
│  • 运行中     (3)  │  ┌──────────────────────────────────────────────┐ │
│                   │  │ [等待确认规划] 实现插件热加载机制               │ │
│  项目列表          │  │  ✓ GPT 规划 ──▶ [待批准] ──▶ Claude ──▶ Gemini│ │
│  ● Tandock   2/1  │  │  [查看 plan.md]  [批准并开始实现]              │ │
│  ○ ProjectB  1/0  │  └──────────────────────────────────────────────┘ │
│  ○ ProjectC       │  ▼ 进行中 (3)                                      │
│                   │  ┌──────────────────────────────────────────────┐ │
│  [+ 添加项目 ⌘O]   │  │ 修复 Worktree 清理竞争条件          运行 2m14s │ │
│  [⚙ 插件与流水线]  │  │  ✓ GPT ──▶ ● Claude 实现中 (改3文件) ──▶ Gemini│ │
│                   │  └──────────────────────────────────────────────┘ │
│                   │  ▼ 待开始 (4)   /   ▶ 已完成 (3)                    │
└───────────────────┴────────────────────────────────────────────────────┘
```

**点进任意一条待办（任务详情页）**：
- **顶部栏**：返回待办列表 + 动态 Step 切换 Tab（如 `[Step 1]` `[Step 2]` `[+ 追加步骤]`）+ 分支/Worktree 状态 +「验收提交」按钮。
- **主内容区**：当前选中 Step 的**统一插件对话流**（折叠工具卡片、思考块、内联审批按钮、插件专属 `custom_actions` 工具栏、底部纠偏输入框；支持右上角一键切到 PTY 兜底终端）。
- **右侧可折叠抽屉**：`Artifacts`（可查看/编辑当前任务产物） / `Diff`（高风险文件置顶） / `Proof`（测试与构建铁证列表）。

---

## 8. 分阶段实施路线图

| 阶段 | 目标 | 核心交付物 |
|---|---|---|
| **M1：Daemon 骨架** | 在现有 SwiftPM 中跑通无头守护进程 | 拆分零 AppKit 依赖的 `TandockEngine`；新增 `TandockDaemon` (`tandockd`)；实现 Unix Socket + JSON-RPC 2.0 通信；扩展 SQLite 表结构（`task_steps` / `task_artifacts` / `step_events`）。 |
| **M2：常驻 Bun 插件运行时** | 摆脱硬编码 CLI，跑通统一对话事件 | 由 `tandockd` 托管唯一常驻 Bun Plugin Runtime（内置通用 ACP Client + Adapter Loader + `healthCheck` + PTY 兜底）；完成首批插件（1 个原生 ACP + 1~2 个私有 Adapter）。 |
| **M3：待办首页与详情 UI** | 上线独立待办工作台（V1 单步直出可用） | 在 `TandockApp` 中实现「左侧项目 + 首页待办列表 + 统一 Step 详情页 + Diff/Proof 展示」，与现有终端画布可平滑切换。 |
| **M4：声明式 Workflow 闭环** | 跑通多 Agent 协作与按需隔离 | 实现声明式 Workflow 加载（全局 + 项目级）、事后动态 `step.append`、按需 Git Worktree + 初始化钩子、只读保护与半自动返工。 |
