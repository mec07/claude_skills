---
name: ModelRouting
description: Route subagents to a model tier (fast/standard/deep/frontier) using the model family and dispatch tool native to the active harness (Cursor/Grok Build, Claude Code, OpenAI Codex, GitHub Copilot CLI and VS Code). Applies automatically whenever dispatching subagents.
---

# Model Routing

Pick a tier by task, detect the harness, then pass that harness's native `model` (and effort, where supported) on every dispatch. Never omit `model` unless the harness locks it: omitted means inherit the parent session model, often the priciest.

## Step 1: Pick the tier

| Task type | Tier | Rationale |
|---|---|---|
| Planning, architecture, brainstorming, design | deep | Hard trade-offs and design judgment |
| Code review, security review | deep | Catches subtle logic, concurrency and auth bugs |
| Debugging, root-cause analysis | deep | Multi-hop hypothesis testing |
| Cross-cutting refactoring | deep | Broad invariants across many files |
| Feature implementation, multi-file changes | standard | Strong coding at a fraction of deep's cost |
| Test writing | standard | Pattern-following with edge-case coverage |
| Search, exploration, renames, formatting, test/lint runs | fast | Mechanical; 10–80× cheaper than deep |

**frontier is escalation-only.** deep (e.g. Opus) is reliable for nearly everything; frontier costs ~2× deep. Never pick frontier first. Use it only when:
- a deep subagent already failed or stalled on this task, and better context did not fix it; or
- the user explicitly asks for it.

Name the failed deep attempt in the frontier dispatch prompt.

## Step 2: Detect the harness

Never infer from "which model am I?": routers (Cursor Auto, Copilot Auto) hide the backing model.

### Primary: dispatch tool schema and context blocks (no shell call)

| Dispatch tool signature | Harness |
|---|---|
| `Task` plus an `<available_subagent_models>` block | Cursor / Grok Build |
| `Agent` whose `model` is the alias enum (`opus`, `sonnet`, `haiku`, `fable`) | Claude Code |
| `spawn_agent` with `wait_agent` / `close_agent` (maybe `<model_catalog>`) | OpenAI Codex (CLI, Desktop, IDE) |
| lowercase `task` with `list_agents` / `read_agent` / `write_agent` | GitHub Copilot CLI |
| `runSubagent` taking `"Model Name (Vendor)"` | GitHub Copilot in VS Code |

### Tiebreaker: environment variable names (never print values)

```sh
env | cut -d= -f1 | grep -E '^(COPILOT_CLI|COPILOT_AGENT|CURSOR_AGENT|CURSOR_SANDBOX|CURSOR_CONVERSATION_ID|GROK_SESSION_ID|CODEX_THREAD_ID|CODEX_CI|CODEX_SANDBOX|CLAUDE_CODE_CHILD_SESSION|CLAUDECODE|OPENCODE|GEMINI_CLI|PI_CODING_AGENT)$'
```

First match wins. Order matters: Copilot CLI also sets `CLAUDE_PLUGIN_ROOT`, and IDE terminals can inherit `CLAUDECODE`.
1. `COPILOT_CLI` / `COPILOT_AGENT` → GitHub Copilot CLI
2. `CURSOR_AGENT` / `CURSOR_SANDBOX` / `CURSOR_CONVERSATION_ID` / `GROK_SESSION_ID` → Cursor / Grok Build
3. `CODEX_THREAD_ID` / `CODEX_CI` / `CODEX_SANDBOX` → OpenAI Codex
4. `CLAUDE_CODE_CHILD_SESSION` (strongest; absent in human IDE shells) / `CLAUDECODE` → Claude Code
5. `OPENCODE` / `GEMINI_CLI` / `PI_CODING_AGENT` → multi-provider CLI; pick from the dispatch tool's listed models in the session's provider family.

## Step 3: Map tier to model

Validate every slug against the live catalog (`<available_subagent_models>`, `<model_catalog>`, `/model`, or the tool description). Prefer a newer version of the same family when listed; if a model is not allowed for the account, step down within the family.

| Tier | Cursor / Grok Build | Claude Code | OpenAI Codex |
|---|---|---|---|
| fast | `grok-4.7-low` | `haiku` | `gpt-6-luna`, effort `low` |
| standard | `grok-4.7-medium` | `sonnet` | `gpt-6.2-sol`, effort `medium` |
| deep | `grok-4.7-high` | `opus` | `gpt-6.2-sol`, effort `high` |
| frontier | `grok-4.7-xhigh` | `fable` | `gpt-6.3-astra`, effort `high` or `xhigh` |

GitHub Copilot is multi-family: see its section below.

### Cursor / Grok Build
- Grok only. Dispatch `grok-*` even when the parent session runs Claude, GPT or Auto.
- Never use `-fast` slugs unless the user asks for Fast: they buy speed, not savings.
- Fallback if 4.7 is absent: `cursor-grok-4.6-{low,medium,high,xhigh}`.
- Never pass `model` with `resume`; resumed subagents keep their model.
- `Task(subagent_type: "generalPurpose", model: "grok-4.7-medium", description: "...", prompt: "...")`

### Claude Code
- `Agent` `model` accepts only `opus`, `sonnet`, `haiku`, `fable`. Full IDs (e.g. `claude-opus-5-6`) fail with `InputValidationError`; they work only in `.claude/agents/*.md` frontmatter.
- Aliases resolve to the newest of each family (currently Opus 5.6, Sonnet 5.6, Haiku 5.5, Fable 5.2).
- Optional `effort`: `low`, `medium`, `high`, `xhigh`, `max`.
- `CLAUDE_CODE_SUBAGENT_MODEL_FORCE=1` in settings overrides per-call `model`.
- `Agent(subagent_type: "general-purpose", model: "sonnet", description: "...", prompt: "...")`

### OpenAI Codex (CLI, Desktop, IDE)
- Needs `[features] multi_agent = true` in `~/.codex/config.toml`.
- `spawn_agent` takes `task_name`, `message`, `fork_turns` (`all`/`none`), `model`, `reasoning_effort` (`none`, `minimal`, `low`, `medium`, `high`, `xhigh`).
- Use `fork_turns: "none"` when overriding `model`. Close finished agents with `close_agent`.
- Visual/UI/computer-use subtasks: `gpt-6.1-terra`. ChatGPT Free/Go plans expose only `gpt-6-luna`.
- Input above 272K tokens doubles OpenAI prices.
- `spawn_agent(task_name: "implement_auth", fork_turns: "none", model: "gpt-6.2-sol", reasoning_effort: "medium", message: "...")`

### GitHub Copilot (CLI and VS Code)

Copilot brokers many vendors, billed per token in GitHub AI Credits.

**Rules**
- standard/deep/frontier: stay in the parent session's vendor family.
- fast: any family's cheap model is fine; routing down is never clamped.
- **Cost clamp:** `task` and `runSubagent` silently downgrade a subagent to the parent model when the target costs more than the parent (unless a custom `.agent.md` sets `modelPolicy: "required"`). frontier only works from a frontier-priced session. If the session family lacks a tier, escalating to a pricier family is usually clamped: do the work in the session model or ask the user to switch.
- **CLI on Auto:** subagents inherit the resolved session model and ignore `model`.
- **ID format:** CLI `task` takes lowercase IDs from `/model` (e.g. `claude-opus-5.6`, `gpt-6.2-sol`). VS Code `runSubagent` takes `"Model Name (Vendor)"` (or `<vendor>/<group>/<id>` for BYOK). Never guess Gemini/Grok/MAI IDs: read them from `/model` or the tool description.
- Built-in CLI agents already default cheap: `explore` and `task` → GPT-5.6 Luna; `research` → Haiku 4.5.

**Family map** (input/output USD per 1M tokens, GitHub pricing Dec 2026)

| Tier | Anthropic | OpenAI | Google | xAI | Microsoft |
|---|---|---|---|---|---|
| fast | Claude Haiku 5.5 $0.10/$0.50 | GPT-6 Luna $0.10/$0.50 | Gemini 4 Hydrogen $1.50/$7.50 (prefer cross-family fast) | none: cross-family fast | MAI Code 2 Flash $0.05/$0.25 |
| standard | Claude Sonnet 5.6 $2/$10 | GPT-6.2 Sol $2/$10 | Gemini 4 Neon $3/$15 | Grok 4.7 $2/$6 | MAI Code 2 $0.50/$2.50 |
| deep | Claude Opus 5.6 $4/$20 | GPT-6.2 Sol, high effort | Gemini 4 Carbon $4/$20 | none | none |
| frontier | Claude Fable 5.2 $8/$40 | GPT-6.3 Astra $8/$40 | none | none | none |

**Pricing gotchas**
- Claude Haiku 5.5 rises 5× above 100K input tokens ($0.50/$2.50). For large-context fast work prefer GPT-6 Luna.
- OpenAI doubles above 272K input tokens.
- MAI Code 2 and 2 Flash are promo prices until 17 May 2027, then double ($1/$5 and $0.10/$0.50).
- Never pick superseded models that cost more: Claude Fable 5.1 ($10/$50), GPT-6 Astra ($10/$50). GPT-6.2 Astra costs the same as 6.3: prefer 6.3.

## Deviation and self-improvement

- Deviate when context warrants (trivial single-file refactor → standard; subtle race-condition test → deep). Say why in the dispatch prompt.
- The main conversation model is the user's choice; this skill governs subagent dispatch only.
- When a tier proves too weak, or wastefully strong, for a scenario, add or refine a row in the Step 1 table with the rationale.
