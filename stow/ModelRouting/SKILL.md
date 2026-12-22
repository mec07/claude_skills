---
name: ModelRouting
description: Route subagents to the right model tier (deep/standard/fast) based on task type, using the model family native to the current harness (Cursor → Grok, Claude Code → Claude, Codex/ChatGPT → OpenAI). Applies automatically when dispatching agents.
---

# Model Routing

Route subagents by task type to a tier, then map the tier to the current harness's model family. Advisory with a strong default — deviate when context warrants it, and justify the deviation.

## Step 1: Pick the tier

| Task Type | Tier | Rationale |
|---|---|---|
| Planning, architecture, brainstorming, design | deep | Best reasoning for complex decisions |
| Code review | deep | Deep reasoning catches subtle issues |
| Debugging / root cause analysis | deep | Complex reasoning needed |
| Refactoring | deep | Cross-cutting changes need deep reasoning to avoid getting stuck |
| Code implementation, feature work | standard | Fast and capable for writing code |
| Test writing | standard | Follows patterns, doesn't need deepest reasoning |
| Simple lookups, renames, file searches, formatting | fast | Cheapest, fast enough for mechanical tasks |

## Step 2: Detect the harness

Detect from the tools you have, not from what model you think you are (models often cannot name themselves, e.g. under Cursor Auto).

| Signal | Harness | Family |
|---|---|---|
| `Task` tool with Cursor model slugs (`grok-*`, `cursor-grok-*`, …) | Cursor | Grok — always, even if the session model is Claude/GPT (cost) |
| `Agent` tool accepting `opus` / `sonnet` / `haiku` | Claude Code | Claude |
| Codex / ChatGPT subagent tool accepting `gpt-*` / `o*` models | Codex / ChatGPT | OpenAI |

Unknown harness → use only models the dispatch tool lists; prefer its cheapest family that covers the tier.

## Step 3: Map tier to model

| Tier | Cursor (Grok) | Claude Code | Codex / ChatGPT (OpenAI) |
|---|---|---|---|
| deep | `grok-4.7-high` | `opus` | flagship model, high reasoning effort |
| standard | `grok-4.7-medium` | `sonnet` | flagship model, medium reasoning effort (or standard model) |
| fast | `grok-4.7-low-fast` | `haiku` | mini model, low reasoning effort |

- Always pick slugs from the dispatch tool's own model list; prefer the newest version of the family.
- Cursor heavier option: `grok-4.7-xhigh`. Never dispatch Claude or OpenAI models from Cursor.
- OpenAI names churn: choose the newest flagship and mini models the tool accepts rather than hard-coded names.

```
Task(model: "grok-4.7-high", prompt: "Review this PR for correctness...")      # Cursor
Agent(model: "sonnet", prompt: "Implement the user auth flow...")              # Claude Code
```

Never omit `model`: an omitted model inherits the session model, which may be the most expensive one available.

## Deviation Policy

- Default to the table assignment
- Deviation is allowed when context warrants it (e.g., a trivial rename-style refactor might warrant standard instead of deep)
- When deviating, state why briefly in the agent prompt
- This skill applies only to subagent dispatch — the main conversation model is the user's choice

## Self-Improvement

When a subagent produces a poor result and the likely cause is the model choice (e.g., fast tier struggled with a task that needed deeper reasoning, or deep was overkill for something mechanical), update the tier table in this file with the new scenario.

How to apply:
1. Identify the task type that was misrouted
2. Add a new row to the tier table, or refine an existing row's scope, to cover the scenario
3. Include a brief rationale so future routing decisions are informed
