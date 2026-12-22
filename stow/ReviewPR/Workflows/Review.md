# Review Workflow

Analyze a PR/MR and create a **pending** review with inline comments on the diff:

- **GitHub:** `PENDING` review via `gh api` (user submits in the GitHub UI)
- **GitLab:** Draft Notes via `glab mr note draft` (user publishes in the GitLab UI)
- **If drafts cannot be opened:** structured conversation fallback — see [Reference/ConversationFallback.md](../Reference/ConversationFallback.md)

"PR" and "MR" are synonyms.

## Voice Notification

```bash
curl -s -X POST http://localhost:8888/notify \
  -H "Content-Type: application/json" \
  -d '{"message": "Reviewing pull request"}' \
  > /dev/null 2>&1 &
```

Running the **Review** workflow in the **ReviewPR** skill...

---

## Step 0: Host and Auth Resolution

**Before any forge call**, follow [Reference/HostAndAuth.md](../Reference/HostAndAuth.md) and FetchPR's matching doc:

1. Detect forge from `git remote get-url origin` (GitHub vs GitLab).
2. Probe auth: `gh auth status` (GitHub); `glab auth status` + GitLab MCP namespace `plugin-gitlab-GitLab` (GitLab).
3. Prefer CLI. For GitLab fetch, if `glab` is missing but MCP is authed, fetch via MCP. For GitLab **write**, drafts require `glab` (or Draft Notes via `glab api`); never publish via MCP.
4. If nothing usable is authenticated, stop and ask the user to auth — do not proceed to analysis hoping to post later.

Record `forge` (`github` | `gitlab`) for Step 10.

## Step 1: Fetch PR/MR Context via FetchPR

Use the `FetchPR` skill's `fetch.sh` tool when the matching CLI is authed — it handles number detection from the current branch, repo detection from `git remote.origin.url`, and pulls metadata + CI checks + reviewer states + mergeability + commits in a single call. Importantly, **it exits with code 3 on closed/merged PRs/MRs** so we don't waste effort building a review on a dead change.

```bash
# Default: PR/MR from current branch, repo from origin
~/.claude/skills/FetchPR/Tools/fetch.sh

# Explicit number / repo (GitLab: IID; nested groups OK)
~/.claude/skills/FetchPR/Tools/fetch.sh --pr {PR_NUMBER} --repo {OWNER/REPO}
```

If only GitLab MCP is authed, gather the same sections via MCP per FetchPR HostAndAuth (do not call `fetch.sh`).

If `fetch.sh` exits 3, the PR/MR is closed or merged — stop and ask the user for the new number. Do not attempt to chase successors.

From the output, note:
- **Scale** (additions, deletions, changed file count) — drives the review strategy in Step 4
- **`mergeStateStatus`, `reviewDecision`, CI checks** — contextual; if CI is failing for unrelated reasons, mention briefly in the **chat** summary (Step 11), not on the forge
- **Head commit SHA** — needed for Step 10. From commits, or `--json` → `jq '.pr.commits[-1].oid'`. On GitLab also note `pr.diff_refs` (`base_sha`, `start_sha`, `head_sha`) and `pr.project_path` / `pr.iid`.

If you need the data structured for downstream parsing, pass `--json`. See `~/.claude/skills/FetchPR/Workflows/Full.md` for the full output schema.

## Step 2: Read CLAUDE.md, JIRA Tickets, and Existing Review Comments

**Read the project's CLAUDE.md files** — both the root CLAUDE.md and any CLAUDE.md files in directories touched by the PR. These contain project-specific conventions and rules that the review must check against.

**Fetch linked JIRA tickets for context.** Scan the PR title, body, branch name, and commit messages for JIRA ticket references. These can have various project prefixes — e.g. `ABC-1234`, `ABC-567`, `ABC-890` — so look for any pattern matching `[A-Z]+-\d+`. For each reference found, use the JIRA skill to fetch the ticket details — summary, description, acceptance criteria, and comments. If the ticket is assigned to an epic, also fetch the epic — sometimes the epic contains all the context and the ticket itself has very little. This gives you the author's intent and the business context behind the changes. Remember: the author has more context than you do about what they are trying to achieve. The JIRA ticket and its epic help close that gap.

**Read existing review comments on the PR before drafting new ones.** This is critical — duplicating points that CodeRabbit or a human reviewer has already raised wastes the author's time and signals you didn't read the discussion. Use FetchPR's Comments workflow to pull both unresolved inline threads AND review-level summaries (CodeRabbit nitpick sections live in the review summary, not as inline threads):

```bash
# Unresolved threads + all review summaries
~/.claude/skills/FetchPR/Tools/fetch.sh

# Include resolved threads too — useful for "has this concern been seen before?"
~/.claude/skills/FetchPR/Tools/fetch.sh --all
```

For each existing comment, decide:
- **Already raised, still open** — do not re-raise. If you have new evidence, add a follow-up reply rather than a fresh comment (note this in the chat summary).
- **Already raised and resolved** — only re-raise if you genuinely believe the resolution is wrong, and explicitly acknowledge the prior thread.
- **Outdated (`[OUTDATED]` flag)** — the diff has shifted beneath the comment; treat as historical context, not a live concern.

See `~/.claude/skills/FetchPR/Workflows/Comments.md` for the full schema and bot-author quirks (e.g. `coderabbitai[bot]` vs `coderabbitai`).

## Step 3: Fetch Changed Files and the Diff

Use FetchPR's `diff.sh` for both the file list and the diff content:

```bash
# File list only — for categorisation
~/.claude/skills/FetchPR/Tools/diff.sh --names-only

# Full unified diff — small/medium PRs
~/.claude/skills/FetchPR/Tools/diff.sh

# Save to disk — REQUIRED for large PRs to avoid blowing the context window
~/.claude/skills/FetchPR/Tools/diff.sh --save /tmp/pr-{PR_NUMBER}.patch

# Limit to specific files
~/.claude/skills/FetchPR/Tools/diff.sh --files 'path/to/dir/*'
```

**Default to `--save` when the PR has > ~30 changed files or > 1500 changed lines.** Read sections from the saved file as needed rather than dumping the entire diff into context. See `~/.claude/skills/FetchPR/Workflows/Diff.md` for all flags.

Categorise files by type/area. This determines:
- Which specialised review aspects apply
- How to partition work for parallel agents
- Which CLAUDE.md rules are relevant

## Step 4: Launch Review Analysis

### Phase 1: Analyse Using CodeReview Lenses (Internal Only)

Read the CodeReview skill's analytical framework at `~/.claude/skills/CodeReview/Workflows/Review.md`. Run each of the **5 Lenses** against the diff:

1. Architecture & Responsibility (SRP / DIP)
2. Type Safety & Contracts
3. State Management
4. Testing
5. Pragmatics & Maintainability

For each finding, record it internally with the CodeReview severity tier (🔴🟠🟡🟢), the file:line, and a short description of the issue.

**GATE: Do NOT write any PR comments during Phase 1.** This phase produces raw analytical findings only — working memory, not output. Complete the full 5-lens pass before moving to Phase 2.

### Phase 2: Translate to ReviewPR Voice

Take every raw finding from Phase 1 and translate it into ReviewPR's output format. This means two transformations:

**1. Severity → Confidence score** (determines whether the finding survives the threshold):

| CodeReview Tier | Confidence | Outcome |
|----------------|-----------|---------|
| 🔴 Critical | 90-100 | Becomes an inline comment |
| 🟠 Significant | 80-89 | Becomes an inline comment |
| 🟡 Worth Noting | 60-79 | Dropped — below the >= 80 threshold |
| 🟢 What's Good | N/A | On the forge: optional 👍 inline comment and/or Step 11 "Things I liked" when drafts succeed. In **conversation fallback**: skip entirely (no praise in the numbered chat list) |

**2. Severity emoji → ReviewPR intent emoji.** The CodeReview colour emojis (🔴🟠🟡🟢) must NEVER appear in PR comments. Replace them with the ReviewPR intent emojis from Step 8 (💭 ❓ 🔧 👍 ⛏️ etc.). Choose the intent emoji based on what the comment is doing:

| If the comment is... | Use |
|----------------------|-----|
| Asking about a potential bug or concern | ❓ |
| Confused or uncertain, asking the author to clarify intent | 🤔 |
| Thinking through an alternative approach | 💭 |
| Suggesting a concrete change | 🔧 |
| A minor style/formatting observation | ⛏️ |
| Praising something well done | 👍 😊 💯 |
| A future improvement idea | 🌱 |
| An out-of-scope observation | 📌 |

**3. Rephrase into collaborative voice.** Every finding must be rewritten as spoken English from a teammate — questions, suggestions, and collaborative proposals. No headings, no bold severity labels, no report-style language. See Step 8's Tone and Voice section for the full voice guide and examples.

After Phase 2, proceed to the PR size routing below to determine execution strategy.

---

### Small PRs (<500 lines): Single-pass

Fetch the entire diff and review in one pass.

### Medium PRs (500-1500 lines): Chunked

Read diff in ~500-line chunks. Analyse sequentially.

### Large PRs (1500+ lines): Parallel Specialist Agents

Launch 2-4 parallel agents, each with a different focus:

| Agent | Focus | What it checks |
|-------|-------|----------------|
| **Bug Hunter** | Correctness | Logic errors, null handling, race conditions, missing edge cases, incomplete implementations, parity gaps (e.g., migration mismatches) |
| **Guidelines Checker** | CLAUDE.md compliance | Project conventions, naming, import patterns, framework rules, testing practices |
| **Security Reviewer** | Security | Injection vulnerabilities, credential exposure, permission/ACL gaps, auth issues, input validation |
| **History Checker** | Git context | `git blame` on modified files, prior PR comments on same files, whether changes align with historical patterns |

### Massive PRs (5000+ lines): Full Parallel

Launch 4-8 agents partitioned by file group AND review aspect.

## Step 5: Cross-System Impact Analysis

Launch a research agent to check whether the PR's changes could have unexpected ripple effects elsewhere in the codebase. This is critical — in a large codebase, changing one thing in one place can break something in a completely separate area that the PR hasn't touched.

The agent should:

1. **Identify what changed semantically** — not just which files, but what contracts, formats, or behaviours shifted. For example: message formats, database schemas, API response shapes, event payloads, shared constants, interface definitions.
2. **Search for consumers and dependents** — grep the codebase for anything that reads, parses, or depends on the things that changed. Look beyond the files in the diff.
3. **Flag potential breakage** — where a consumer elsewhere in the codebase assumes the old format, schema, or behaviour and would break silently or loudly after this change.

Only flag cross-system impacts where there is concrete evidence of a dependent — a specific file and line that reads the thing that changed. Do not flag hypothetical or generic "this could affect something" concerns.

If cross-system impacts are found, they become high-confidence findings (90+) in Phase 2 and get surfaced as 🤔 or ❓ comments — asking the author whether they've considered the impact on the specific dependent, not telling them to fix it.

## Step 6: Confidence Scoring

Rate every potential finding on a 0-100 confidence scale:

| Score | Meaning |
|-------|---------|
| 0-25 | Likely false positive or pre-existing issue |
| 26-50 | Might be real, but could be a nitpick not in CLAUDE.md |
| 51-75 | Valid but low-impact issue |
| 76-89 | Important issue — verified it's real and impactful |
| 90-100 | Critical — confirmed bug, security hole, or explicit CLAUDE.md violation |

**Only report issues with confidence >= 80.** Quality over quantity.

### What is a False Positive (DO NOT flag)

- Pre-existing issues on unmodified lines
- Things a linter, typechecker, or CI would catch (formatting, imports, type errors)
- Pedantic nits a senior engineer wouldn't mention
- General code quality concerns not called out in CLAUDE.md
- Issues silenced by explicit lint-ignore comments
- Functionality changes that are clearly intentional

## Step 7: Read Related Source Files

When the diff alone isn't sufficient:
- Read full source files being modified (not just diff hunks)
- Check callers of modified functions/modules
- Verify interfaces match between producers and consumers
- Compare before/after for refactors
- Check git blame for historical context on tricky areas

## Step 8: Build Inline Comments

For each finding that passes the confidence threshold (>= 80), record:

- **`path`**: File path relative to repo root
- **`line`**: Line number in the NEW version of the file. MUST be a line in the diff (added or context line within a hunk)
- **`side`**: Always `"RIGHT"` (comment on new version)
- **`body`**: The review comment in markdown

### Tone and Voice

**Always assume the author:**
- Knows what they are doing
- Has more knowledge and context than you do about what they are trying to achieve
- Has the knowledge to fix things themselves — present options or raise concerns, never prescribe the solution
- Is intelligent and can think things through
- Is autonomous — you are not managing them or telling them what to do
- Has good intentions
- Had good reasons for their choices

These are not guidelines — they are the foundation every comment is built on. If something looks wrong, it's more likely you're missing context than that the author made a naive mistake.

Write comments like you're talking to a teammate. Spoken English, not a report. No headings, no bold severity labels, no em dashes. Keep it human and collaborative.

**Keep it short. This is the rule reviewers break most.**

Two or three sentences is the norm and one is often enough. Say the thing, say why it
matters, ask the question, stop. A rough ceiling is 80 words; the nitpicks should be well
under it.

A comment running long is almost always doing one of these, and none of them belong in an
inline comment:

- Explaining the code back to the author, who wrote it
- Showing your working: every file you checked, every step of the reasoning, every
  possibility you ruled out
- Listing options exhaustively when naming one and asking would do

Length is earned by a genuinely complex finding, never by a thorough investigation.
Investigate exhaustively, then report only the conclusion. If the evidence trail is worth
having at all it goes in the chat summary (Step 11), not in every inline comment.

Too long: "💭 I noticed this diverges from how entity scope handles the same situation on a
`subset` role, and I wanted to flag it rather than object to it. In `leftoverGroups.ts`,
`mostSpecificSubsetMapping` collects every candidate whose residual the group's contains,
ranks them by specificity, and only gives up when the top two tie. Here, two candidates for
one role on one member returns undefined, which drops the whole group for that relation
rather than just that role. Where I think it could bite: ..."

Right: "💭 Entity scope handles this differently: `mostSpecificSubsetMapping` ranks
candidates and only gives up on a tie, whereas this drops the whole group. Deliberate, on
the grounds that guessing across several entities is worse than guessing on one?"

Plain words beat formal ones. "This is what's making CI red" beats "I believe this may be
the cause of the failing check." Contractions are fine.

**Use grammatically complete sentences with an explicit subject.** After the emoji, the first sentence must have a subject — typically the reviewer ("I think...", "I noticed...", "I'm curious about...", "I wasn't sure..."), the author as a question ("What do you think about...", "Have you considered...", "Would it make sense to..."), or a noun phrase from the code ("The old path...", "This loop...", "`paginatedMetrics` is exported but..."). Do not start a comment with a bare adjective or participle phrase like "Curious about...", "Wondering if...", "Worth considering..." — these read as terse and AI-flavoured. If a sentence ends with something like "worth considering?" or "what do you think?", make sure it has its own subject and verb (e.g. "Would it be worth considering?" or "What do you think about X?").

The goal is to never make an enemy. You are on the same team. If something looks wrong, ask a question to understand their reasoning first. If there's a concern, raise it — but trust them to work out the right path forward. Never tell the author what to do.

Bad: "**CRITICAL**: Missing null check on `user` before accessing `user.id`. Will throw at runtime."
Good: "❓ What happens here if `user` is null, say a guest session? Would a guard before `user.id` be worth it?"

Bad: "**IMPORTANT**: This should use a prepared statement to prevent SQL injection."
Good: "💭 The query is built with string interpolation, so a prepared statement would close off the injection surface. What do you think?"

Bad: "You need to add error handling here for the case where the API returns 404."
Good: "🤔 I wasn't sure what the intended behaviour is when the API returns 404 here."

Bad: "This retry logic doesn't have a backoff. Add exponential backoff to avoid hammering the service."
Good: "💭 There is no backoff on this retry, so a struggling service gets hammered. Would exponential be worth adding?"

Bad: "🔴 These `as` casts are unsafe. Use proper typing instead of casting."
Good: "💭 Two `as` casts here, this one and `as Order_By` on line 197. `PaginatedWritableMetricsQueryVariables["order"]` is the generated type, so you could type `initialOrderBy` directly instead:
```ts
const initialOrderBy: PaginatedWritableMetricsQueryVariables["order"] = [
  { metric_definition_id: "asc" },
];
```
Same idea would work for line 197. What do you think?"

Bad: "🟠 You should be importing from .generated.ts files, not .gql. Fix this and the other .gql imports in the file."
Good: "🤔 The .generated.ts files bundle the document with its types, so importing from those tends to be cleaner. Plenty of existing features still use .gql though, so not a blocker. Should we ask in frontend-guild which way we are going?"

Bad: "🟡 paginatedMetrics is exported but unused. Remove it."
Good: "❓ paginatedMetrics is exported but nothing in the PR calls it, only paginatedWritableMetricsForSite. Saving it for later, or can it go?"

The one below is the **exception**, not the template: several concrete safety mechanisms
are genuinely missing and the options have real trade-offs to weigh. Earn it before you
write one this long, and expect to do so once or twice a review at most.

Bad: "🔴 This loop has no flush batching, no buffer error handling, and no delivery callbacks. Use `write_batch` instead."
Good: "💭 The old path through `DerivedTimeSeriesKafkaWriter.write_dts()` had a few producer safety mechanisms that this loop doesn't:
- Flush every 10,000 messages to stay well under the buffer limit
- Count tracking + success logging (`Successfully sent X/Y derived metrics`)

And `write_batch` (used for the mapped path just above) goes further: `producer.poll(0)` every 1,000 messages for delivery callbacks, `BufferError` catch -> flush -> retry, and a verified flush that raises if messages are still queued after timeout.

This loop produces in a tight loop with a single `flush()` at the end. It's probably fine for small batches, but if the unmapped set gets large it could hit the producer buffer limit without the safety net.

There are a few options:
1. Use `write_batch` - call `metric_producer.write_batch(producer, unmapped_metrics, key_getter=lambda m: str(m.site_id))`. Gets you all the batch safety for free. The tradeoff is `write_batch` sends everything to one topic, so you'd lose late-metric routing.
2. Update `DerivedTimeSeriesKafkaWriter` so that `derived_output_topic_name` is optional and when not present go to the default topic. Then keep using `write_dts()` here without passing a derived topic. Lionfish1 keeps working as-is, you get all the existing safety plus the late routing.
3. Put all the safety mechanisms within this loop (this is something that we used to do in this file before introducing `write_batch`)."

Bad: "⛏️ This should be `timezone.unit.test.ts`."
Good: "⛏️ Small nitpick: the rest of the test files use the `*.unit.test.ts` naming convention, so this would be `timezone.unit.test.ts`."

### Emoji Prefixes

Start each comment with one emoji to signal intent (based on https://github.com/erikthedeveloper/code-review-emoji-guide):

| Emoji | When to use |
|-------|-------------|
| 👍 😊 💯 | **Praise.** Something is well done and you want the author to know. Use generously. |
| 🔧 | **Change suggestion.** You think this needs to change. Frame it as a suggestion or question, not a command. |
| ❓ | **Question.** You genuinely want to understand something. Provide enough context so they know what you're asking. |
| 🤔 | **Confused / uncertain.** Something doesn't quite make sense and you'd like the author to clarify their intent. Not a question you know the answer to — genuine uncertainty. |
| 💭 | **Thinking out loud.** Walking through a concern, suggesting an alternative, or reasoning about the code. This is the default for most observations. |
| 🌱 | **Seed for the future.** Doesn't need action now but is worth noting for later. |
| 📝 | **Note.** An observation or fun fact. No action needed. |
| ⛏️ | **Nitpick.** Minor style or formatting thing. Always start the comment with "⛏️ Small nitpick:" since not everyone knows what the pick emoji means. |
| ♻️ | **Refactor idea.** A more substantial restructuring suggestion with context on why. |
| 🏕️ | **Leave it cleaner.** Boy scout rule opportunity, typically unrelated to the PR's main changes. |
| 📌 | **Out of scope.** Worth tracking but not for this PR. |

Prefer 💭 and ❓ as your defaults. Use 💡 sparingly (it can read as patronising). When in doubt, go with 💭 or no emoji at all.

### Comment Quality Rules

- Be specific with variable names, line references, and concrete suggestions
- Explain why something matters, not just that it's "wrong"
- Reference related code or git history when relevant to support your point
- **Never cite guidelines, rules, or documentation by name.** Do not reference "the coding guidelines", "the project guidelines", "CLAUDE.md", or any rule document in a comment. If a convention exists, just suggest it naturally as something the codebase does. No human reviewer says "per the coding guidelines" - they just know the convention and mention it casually.
- **No em dashes (`—`).** Use a regular dash (`-`), a comma, or rephrase the sentence. Em dashes are a strong AI tell.
- **No arrow characters (`→`).** If you need an arrow, use `->`.
- **No attribution or signature lines.** Never add "Review by PAI", "Generated by", "Reviewed by AI", or any similar footer/signature to inline comments. The review should read as if a human teammate wrote it.
- **No overarching forge comment.** Never post an MR/PR-level summary note or non-empty GitHub review `body`. Inline comments only on the forge; chat summary only in conversation.
- Use forge permalinks with full SHA (GitHub `blob/{sha}/...#L…`, GitLab `-/blob/{sha}/...#L…`) — see Step 10
- One topic per comment, don't bundle unrelated things
- Frame suggestions as questions or collaborative proposals ("would it make sense to...", "have you considered...", "what do you think about...")

### Finding the Correct Line Number

The `line` field must reference a line that exists in the diff hunk. The line number refers to the line in the NEW file (after changes).

- Added lines (`+` prefix): use the new file line number
- Context lines (no prefix): use the new file line number
- Removed lines (`-` prefix): CANNOT comment on these — use the nearest context or added line instead

## Step 9: Verify Comment Accuracy

**GATE: Do NOT post any comments to the forge until every comment has passed verification.**

The examples in this skill show detailed, well-researched comments that reference specific function names, method signatures, line numbers, and code behaviours. It is critical that every factual claim in a comment is verified against the actual codebase — never assume or fabricate details to match the level of detail shown in the examples. A shorter, accurate comment is always better than a detailed, wrong one.

For each drafted comment, verify:

1. **Named functions, methods, classes exist.** If a comment references `write_batch` or `DerivedTimeSeriesKafkaWriter`, grep the codebase and confirm they exist and behave as described. If you cannot find them, remove the reference or rewrite the comment without it.
2. **Line numbers are correct.** Re-read the file and confirm the line number still matches what the comment describes. Line numbers shift during rebases.
3. **Described behaviour is accurate.** If a comment says "this method flushes every 10,000 messages", read the method and confirm. Do not describe behaviour you haven't verified by reading the code.
4. **Code suggestions compile.** If a comment includes a code snippet as a suggestion, check that the types, imports, and variable names used in the snippet actually exist in the codebase.
5. **Cross-references are real.** If a comment says "the mapped path just above uses `write_batch`", confirm that code path exists in the diff or file.

**If a claim cannot be verified:** Remove it from the comment. Rewrite the comment with only what you can confirm. If removing the unverified claim makes the comment empty or pointless, drop the comment entirely.

**If you are unsure whether something is true:** Do not include it. Uncertainty is not a reason to guess — it is a reason to omit or to phrase it as a genuine question (❓ or 🤔) rather than a factual statement.

## Step 10: Create Pending / Draft Review

Branch on `forge` from Step 0. **Never auto-submit or publish.** The user edits and submits/publishes in the forge UI.

**Hard ban (GitLab):** Do **not** use MCP `save_merge_request_review` (`create_diff_note`, `submit_review`, `create_note`, etc.) or `glab mr note draft publish` / Draft Notes `bulk_publish`. Those post under the user's name immediately. If drafts cannot be staged, use [ConversationFallback.md](../Reference/ConversationFallback.md).

### 10A — GitHub: PENDING review via API

Get the head commit SHA:
```bash
gh pr view {PR_NUMBER} --repo {OWNER/REPO} --json commits --jq '.commits[-1].oid'
```

**Two important quirks of the GitHub Create-Review API to get right or it 422s:**

1. **Do NOT pass `event`.** Omit it. Pending is the default state. Passing `event: "PENDING"` is rejected — the API only accepts `APPROVE`, `REQUEST_CHANGES`, or `COMMENT` here, and any of those would *submit* the review immediately, which is the opposite of what we want.
2. **Do NOT mix `-f` flags with `--input` for nested arrays.** `comments` is an array of objects; that can't be expressed via `-f`. Build a single JSON object containing `commit_id`, `body`, and `comments` and pass the whole thing via `--input`. Mixing `-f body=...` with `--input file.json` causes `gh` to silently drop the `-f` fields (or send malformed payload) and the API rejects it.
3. **No overarching review body.** Set `"body": ""`. Do **not** write an overall impression, "things I liked", comment counts, or "pending review" footer on the forge. That prose belongs only in the chat summary (Step 11). Inline `comments` are the only forge-side content.

Write the **full review payload** to `/tmp/pr-review-{PR_NUMBER}.json` as a single object:
```json
{
  "commit_id": "{HEAD_COMMIT_SHA}",
  "body": "",
  "comments": [
    {
      "path": "src/handlers/auth.ts",
      "line": 42,
      "side": "RIGHT",
      "body": "❓ I'm curious about what happens here if `user` is null, like from a guest session. Would it be worth adding a guard before accessing `user.id`?"
    }
  ]
}
```

Create the pending review by passing the whole payload via `--input`:
```bash
gh api repos/{OWNER}/{REPO}/pulls/{PR_NUMBER}/reviews \
  --method POST \
  --input /tmp/pr-review-{PR_NUMBER}.json \
  --jq '{id: .id, state: .state, html_url: .html_url}'
```

Expected response: `{"state":"PENDING", "html_url":"...#pullrequestreview-..."}`. If you get HTTP 422, re-check that `event` is absent and that no `-f` flags are mixed with `--input`.

GitHub API accepts up to ~50 comments per review. If you have more:
1. Include all Critical and Important findings as inline comments
2. Group related Minor findings into a single comment on the most relevant line
3. Put overflow Minor findings in the **chat** summary (Step 11), not in a forge review body

### 10B — GitLab: Draft Notes via glab

GitLab's pending equivalent is **Draft Notes** (author-only until published). Prefer the experimental CLI; fall back to the Draft Notes REST API via `glab api` if the subcommand fails.

1. Resolve project path + MR IID + `diff_refs` (from Step 1 JSON: `pr.project_path`, `pr.iid`, `pr.diff_refs`).
2. For each **inline** comment only (always pass `--file` and `--line`):
```bash
glab mr note draft create {IID} -R {GROUP/PROJECT} \
  --file {path} --line {line} \
  -m "{body}"
```
3. **Never** create an MR-level draft note without `--file` (no overarching summary on the forge). Keep praise, conflict heads-ups, and "left N comments" for the chat summary (Step 11) only.
4. **Do not** run `glab mr note draft publish` or `bulk_publish`. The user publishes from the GitLab UI.
5. If a single draft fails (bad position, experimental CLI error): put **that** comment into the conversation fallback format; continue creating drafts for the rest.
6. If draft creation fails entirely (no `glab`, auth failure, API unavailable): full conversation fallback for **all** comments — see Step 12.

**Where the user finds drafts in GitLab:** Changes tab → **Review** (pending comments). They do **not** appear as published discussions on Overview until the user publishes.

Draft Notes REST fallback (when `mr note draft create` is missing/broken):
```bash
# project path URL-encoded; position uses diff_refs from the MR
glab api --method POST "projects/{urlencoded_path}/merge_requests/{IID}/draft_notes" \
  --field "note={body}" \
  --field "position[base_sha]={base_sha}" \
  --field "position[start_sha]={start_sha}" \
  --field "position[head_sha]={head_sha}" \
  --field "position[position_type]=text" \
  --field "position[new_path]={path}" \
  --field "position[old_path]={path}" \
  --field "position[new_line]={line}"
```

### Permalinks in comments

- GitHub: `https://github.com/{owner}/{repo}/blob/{full_sha}/{path}#L{start}-L{end}`
- GitLab: `https://{host}/{project}/-/blob/{full_sha}/{path}#L{start}-{end}` (use `diff_refs.head_sha`)

## Step 11: Present Summary to User

**When pending/draft posting succeeded** (all or most comments on the forge):

```
PR/MR #{NUMBER} review is up (pending/draft): {URL}

Left {N} comments on the diff. Mostly {brief characterisation, e.g. "questions about the migration logic and a couple of suggestions"}.

Things I liked:
- {specific positive callout}
- {another if warranted}

The review is only visible to you. Have a look, edit or remove anything that doesn't land right, then submit/publish when you're ready.
```

Also write the full review to `/tmp/pr-review-{NUMBER}.md` or `/tmp/mr-review-{IID}.md` as a local backup.

**DO NOT paste the full review into the conversation** when drafts succeeded — inline comments on the diff are the primary output. The conversation summary is a pointer.

**When using conversation fallback** (Step 12): the chat **is** the primary output — follow ConversationFallback.md exactly. Do **not** use the "Things I liked" block above in fallback mode; skip positive feedback there too.

## Step 12: Handle Errors and Conversation Fallback

**If the forge rejects a single comment** (e.g. line not in diff): skip attaching it as a draft/pending note, note it in the chat summary, and include it via ConversationFallback layout. Do not stuff rejected comments into an overarching forge review body.

**If pending/draft creation fails entirely** (GitHub Create-Review failure, or GitLab drafts unavailable):

1. Explain in one line why (e.g. "Couldn't open a draft review on GitLab; comments below for you to paste or submit manually.").
2. Write `/tmp/pr-review-{N}.md` or `/tmp/mr-review-{N}.md` as backup.
3. Lay out comments in the conversation using the mandatory format in [Reference/ConversationFallback.md](../Reference/ConversationFallback.md):
   - Numbered `### {N}.` headings (1, 2, 3…)
   - `filename:` / `line:` / `actionable: yes|no` (and `why actionable:` when yes)
   - two lines above, comment line marked with `<<< >>>`, two lines below
   - the comment body
   - horizontal rule + padding between comments
4. **Skip positive feedback** — omit 👍 / "what's good" / praise comments from the chat list entirely.
5. Only include findings that would have been issue/question/suggestion draft notes.

**Never** "recover" by publishing comments to GitLab/GitHub as a substitute for drafts.

## Review Aspects Reference

Use these as a checklist. Not all apply to every PR — select based on what changed.

| Aspect | When | What to check |
|--------|------|---------------|
| **Bug detection** | Always | Logic errors, null handling, race conditions, off-by-one, missing returns |
| **CLAUDE.md compliance** | Always | Project-specific rules, naming, imports, patterns |
| **Security** | Auth/input/API changes | Injection, credential exposure, ACL gaps, input validation |
| **Migration parity** | Config/infra changes | Everything from old system replicated in new |
| **Test coverage** | Test files changed | Tests actually test logic (not mocks), edge cases covered |
| **Error handling** | Error paths changed | Silent failures, catch blocks that swallow, missing error logging |
| **Type safety** | Type definitions changed | Proper validation instead of `as` casting, type guards |
| **Git history** | Complex changes | Prior PR comments on same files, blame context |
| **PR description match** | Always | Does the code actually do what the PR says it does |
