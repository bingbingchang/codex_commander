# Codex Commander 上下文与调度规范

当 Antigravity 调用本地 OpenAI Codex CLI 执行编码、重构、排查或代码审查任务时，必须遵守以下上下文水位与调度规范，避免 Codex 上下文跑到 100% 导致推理质量退化：

1. **60% 自动压缩红线**：
   - 必须保证 Codex 在上下文占用达到当前活跃模型 `context_window` 的 **60% 左右**时自动触发历史压缩（Compaction）。
   - 具体 token 阈值应根据当前模型的 `context_window` 动态折算（例如 500,000 窗口折算为 300,000；400,000 窗口折算为 240,000；272,000 窗口折算为 163,200），严禁硬编码单一模型尺寸。

2. **统一通过插件内置调度器派发**：
   - 优先使用本插件的 `skills/codex-commander/scripts/codex-dispatch.sh` 派发 `run` / `resume` / `review` 任务。
   - 调度器会自动定位本机 `codex` 可执行文件、按需初始化 `$CODEX_HOME/worker.config.toml`（不改写用户原有 `config.toml`）、动态读取当前模型窗口并注入 `-p worker -c model_auto_compact_token_limit=<60%阈值> -c model_post_turn_compact_threshold_percent=60`。
   - 若任何场景下绕过调度器直接调用 `codex` CLI，也必须显式携带 `-p worker` 与 60% 压缩参数。

3. **多轮 `resume` 水位监控与任务拆分**：
   - 每次调用后检查 JSON 回执中的 `context_budget`（尤其是 `last_turn_usage_percent`、`context_window`、`auto_compact_token_limit`）。
   - 大型多模块任务优先拆分为边界清晰的子工单；当连续 `resume` 会话接近 60% 水位时，除依赖 Codex 内置自动压缩外，应在阶段性闭环后提炼精简摘要开启新会话。
