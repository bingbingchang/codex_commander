# Codex Commander — Antigravity Plugin

让 **Google Antigravity** 把你本机的 **OpenAI Codex CLI** 当成“零废话、强纪律”的执行工程师来协同干活：

- **清晰分工**：Antigravity 担任 **Lead Architect & Verifier**（需求对齐、架构设计、拆分零歧义工单、`git diff` 与测试验收、不合格自动打回 `resume`），本地 Codex 担任 **Execution Engineer**（直接改码、跑测试、独立代码审查）。
- **60% 自动压缩红线**：动态读取你当前 Codex 模型的 `context_window`（如 `500k` / `400k` / `272k` / `200k`），自动注入 `60%` 压缩阈值，避免上下文膨胀到 100% 导致推理退化。
- **结构化 JSON 回执**：强制 Codex 输出 `status / summary / changed_files / verification / blockers`，并自动提取 `session_id` 和 `context_budget` 水位遥测。
- **零侵入 & 零手动配置**：不改动你的 `~/.codex/config.toml`；首次运行时自动初始化独立的 `~/.codex/worker.config.toml`（叠加 `-p worker`），内置输出 Schema，开箱即用。

---

## 前置条件

1. 已安装 **Antigravity**。
2. 本机已安装并登录 **OpenAI Codex CLI**（终端运行 `codex --version` 可用，且已完成 `codex login` 或配置好 API Key）。
3. 系统具备 `bash` 与 `python3`（macOS / Linux 默认自带）。

---

## 安装方式

### 方式一：全局安装（所有项目生效，推荐）

```bash
git clone https://github.com/bingbingchang/codex_commander.git ~/.gemini/config/plugins/codex-commander
```

安装完成后无需重启，Antigravity 在下一轮对话会自动加载插件；你也可以在 Antigravity 的 **Customizations / Plugins** 页面随时一键启用或停用 `Codex Commander`。

### 方式二：团队项目级共享（仅当前仓库生效）

将本插件目录放到你的业务仓库下并提交到 Git：

```text
<你的业务仓库>/.agents/plugins/codex-commander/
```

团队其他成员 `git pull` 后，在该项目中使用 Antigravity 即可自动生效，无需各自配置本机目录。

---

## 怎么用

安装完成后，在 Antigravity 对话里直接自然表达即可，例如：

- “用 Codex 帮我重构 `src/auth/` 的 token 刷新逻辑并跑完单测，你负责先定方案并验收。”
- “让 Codex 独立 review 一下当前未提交的改动，列出 P0/P1 隐患。”
- “把排查这个死锁的任务派给 Codex（只读模式）做第二意见诊断。”

### 手动在终端测试调度器（可选）

```bash
# 1) 只读分析模式
~/.gemini/config/plugins/codex-commander/skills/codex-commander/scripts/codex-dispatch.sh run \
  --cwd /path/to/repo \
  --mode readonly <<'EOF'
TASK: Summarize the top-level module layout of this repository.
CONSTRAINTS: Do not edit any files.
EOF

# 2) 独立代码审查（未提交改动）
~/.gemini/config/plugins/codex-commander/skills/codex-commander/scripts/codex-dispatch.sh review \
  --cwd /path/to/repo \
  --uncommitted

# 3) 对指定会话打回重做
~/.gemini/config/plugins/codex-commander/skills/codex-commander/scripts/codex-dispatch.sh resume "<SESSION_ID>" \
  --cwd /path/to/repo <<'EOF'
REJECTED. Fix the failing unit test and re-run verification.
EOF
```

---

## 可选环境变量

| 环境变量 | 默认值 | 说明 |
| :--- | :--- | :--- |
| `CODEX_BIN` | 自动探测（优先 `PATH` 中的 `codex`，其次 `~/.local/bin` / Homebrew / macOS ChatGPT App） | 手动指定 `codex` 可执行文件路径 |
| `CODEX_HOME` | `~/.codex` | 自定义 Codex 配置目录 |
| `CODEX_PROFILE` | `worker` | 指定 Codex `-p <profile>` 名称 |
| `CODEX_WORKER_EFFORT` | `high` | 默认推理强度（`low\|medium\|high\|xhigh\|max\|ultra`，按你的模型支持情况可设为 `xhigh`/`ultra`） |
| `CODEX_COMPACT_PERCENT` | `60` | 自动触发历史压缩的上下文百分比（1–95） |
| `CODEX_CONTEXT_WINDOW` | 自动从 `config.toml` / `models_cache.json` 读取（未知时保守兜底 `272000`） | 手动指定模型上下文窗口大小（tokens） |
| `CODEX_WORKER_SCHEMA` | 优先 `$CODEX_HOME/worker-output-schema.json`，否则使用插件内置 Schema | 自定义输出 JSON Schema 路径 |

---

## 插件目录结构

```text
codex-commander/
├── plugin.json                                     # Antigravity 插件清单
├── README.md                                       # 使用说明
├── LICENSE                                         # MIT 开源协议
├── rules/
│   └── AGENTS.md                                   # 60% 上下文压缩与调度规范（插件开启即生效）
└── skills/
    └── codex-commander/
        ├── SKILL.md                                # Antigravity 指挥官工作流 SOP
        ├── scripts/
        │   └── codex-dispatch.sh                   # 跨平台调度器与 JSON 回执封装
        └── assets/
            ├── worker.config.toml                  # 首次运行自动落地的 Codex worker 配置模板
            └── worker-output-schema.json           # 结构化回执 JSON Schema
```

---

## 安全与隔离说明

- 本插件不包含任何账号凭证、API Key 或私有模型硬编码。
- 首次运行时仅在 `$CODEX_HOME/worker.config.toml` 不存在的情况下复制模板，**永远不会覆盖**你已有的 `worker.config.toml` 或交互式默认配置 `config.toml`。
- 默认编码沙箱为 `workspace-write`，诊断可用 `--mode readonly`，大幅重构建议加 `--worktree` 在独立 Git worktree 中安全隔离执行。
