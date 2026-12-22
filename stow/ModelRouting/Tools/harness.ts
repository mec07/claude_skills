#!/usr/bin/env bun

/**
 * harness.ts — Identify which coding-agent harness launched this process.
 *
 * Usage: bun run harness.ts
 *
 * Prints one line of JSON:
 *   {"harness":"cursor","evidence":["CURSOR_AGENT"],"ambiguous":["claude-code"]}
 *
 *   harness    cursor | copilot-cli | codex | claude-code | opencode | gemini-cli | pi | unknown
 *   evidence   marker variable names that identified the winner (never values)
 *   ambiguous  other harnesses whose markers were also present
 *
 * Detection reads environment variable names only. Values are never printed.
 * It sees the process environment, not the model's tool list, so it cannot tell
 * which dispatch tool the model has; callers combine it with that signal.
 */

type Harness =
  | "cursor"
  | "copilot-cli"
  | "codex"
  | "claude-code"
  | "opencode"
  | "gemini-cli"
  | "pi";

interface Rule {
  harness: Harness;
  markers: string[];
  // Set only on commands the harness itself launches, so it is never merely
  // inherited from an outer harness or an IDE terminal.
  strong: string[];
}

// Order is precedence among non-strong candidates. Copilot CLI and Cursor come
// before Claude Code because CLAUDECODE is also set in IDE-integrated terminals
// and inherited by nested processes.
const RULES: Rule[] = [
  { harness: "copilot-cli", markers: ["COPILOT_CLI", "COPILOT_AGENT"], strong: [] },
  {
    harness: "cursor",
    markers: ["CURSOR_AGENT", "CURSOR_SANDBOX", "CURSOR_CONVERSATION_ID", "GROK_SESSION_ID"],
    strong: [],
  },
  {
    harness: "codex",
    markers: ["CODEX_THREAD_ID", "CODEX_CI", "CODEX_SANDBOX"],
    strong: ["CODEX_CI"],
  },
  {
    harness: "claude-code",
    markers: ["CLAUDE_CODE_CHILD_SESSION", "CLAUDECODE"],
    strong: ["CLAUDE_CODE_CHILD_SESSION"],
  },
  { harness: "opencode", markers: ["OPENCODE"], strong: [] },
  { harness: "gemini-cli", markers: ["GEMINI_CLI"], strong: [] },
  { harness: "pi", markers: ["PI_CODING_AGENT"], strong: [] },
];

// AI_AGENT is a cross-harness convention, but harnesses keep an existing value
// when nested, so it is consulted only when no specific marker is present.
const AI_AGENT_PREFIXES: Array<[string, Harness]> = [
  ["claude-code", "claude-code"],
  ["github-copilot", "copilot-cli"],
  ["opencode", "opencode"],
  ["codex", "codex"],
  ["cursor", "cursor"],
  ["pi", "pi"],
];

type Env = Record<string, string | undefined>;

export interface Detection {
  harness: Harness | "unknown";
  evidence: string[];
  ambiguous: Harness[];
}

function present(env: Env, name: string): boolean {
  const value = env[name];
  return value !== undefined && value !== "";
}

export function detect(env: Env): Detection {
  const candidates = RULES.map((rule) => ({
    rule,
    found: rule.markers.filter((m) => present(env, m)),
  })).filter((c) => c.found.length > 0);

  if (candidates.length === 0) {
    const agent = env.AI_AGENT ?? "";
    // Exact name, or the name followed by a version/variant suffix after "_" or
    // "-" (e.g. claude-code_2-1-337_agent, github-copilot-cli).
    const hit = AI_AGENT_PREFIXES.find(
      ([prefix]) => agent === prefix || agent.startsWith(`${prefix}_`) || agent.startsWith(`${prefix}-`),
    );
    if (hit) {
      return { harness: hit[1], evidence: ["AI_AGENT"], ambiguous: [] };
    }
    return { harness: "unknown", evidence: [], ambiguous: [] };
  }

  const winner =
    candidates.find((c) => c.rule.strong.some((m) => present(env, m))) ?? candidates[0];

  return {
    harness: winner.rule.harness,
    evidence: winner.found,
    ambiguous: candidates.filter((c) => c !== winner).map((c) => c.rule.harness),
  };
}

if (import.meta.main) {
  console.log(JSON.stringify(detect(process.env)));
}
