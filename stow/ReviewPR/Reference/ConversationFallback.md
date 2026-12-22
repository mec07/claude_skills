# Conversation Fallback

Use this layout whenever a pending/draft review **cannot** be opened on the forge:

- GitLab: `glab` missing/unauthed, experimental `mr note draft` fails, or Draft Notes API rejects positions
- GitHub: Create-Review API fails entirely
- Partial failure: any comment that could not be attached as a draft/pending inline note

When pending/draft posting **succeeds**, do **not** dump comments into chat — short summary only (see Review workflow Step 11).

## Lead-in

Start with one line naming the reason, for example:

```text
Couldn't open a draft review on GitLab; comments below for you to paste or submit manually.
```

Also write the full review to `/tmp/mr-review-{IID}.md` or `/tmp/pr-review-{NUMBER}.md` as a local backup.

## What to include (and exclude)

- **Include** only issue/question/suggestion comments that would have been draft inline notes (❓ 💭 ⚠️ style findings).
- **Skip positive feedback entirely** — no 👍 / "what's good" / praise comments in the chat list. Praise is omitted in conversation fallback (unlike the short Step 11 summary when drafts succeed).
- **Number every comment** starting at `1`, in the order you would have posted them.
- **Tag actionability** on every comment (see below).

## Per-comment layout (mandatory)

For **each** included comment, in order, emit exactly this structure. Use a horizontal rule plus blank-line padding **between** comments.

```text
### {N}.

filename: path/to/file.ts
line: 42
actionable: yes | no
why actionable: {one sentence — only when actionable: yes}

  40 | two lines above
  41 | one line above
  42 | <<< comment line >>>
  43 | one line below
  44 | two lines below

❓ The comment body itself in ReviewPR voice...

────────────────────────────────────────

```

### Rules

1. **Number** — `### {N}.` with N = 1, 2, 3… continuous across the whole fallback list (not per-file).
2. **filename** — path relative to repo root (same path used for the draft note).
3. **line** — line number in the **new** file version (the line the comment targets).
4. **actionable** — `yes` or `no` (lowercase).
   - **yes** — the author should change code, add a test/guard, or answer before merge because shipping as-is is risky or incomplete.
   - **no** — optional nit, style preference, or FYI that does not need a reply or change to merge safely.
5. **why actionable** — **required when `actionable: yes`**: one concrete sentence (what breaks / what risk / what decision is needed). **Omit this field entirely when `actionable: no`.**
6. **Code context** — exactly **two lines above**, the comment line, **two lines below**, from the new file version.
   - Near the top: use `(file start)` for missing lines above.
   - Near the end: use `(file end)` for missing lines below.
7. **Mark the comment line** with `<<<` / `>>>` around the source text on that line only.
8. **Comment body** — ReviewPR voice (emoji prefix, collaborative, short). Same body you would have posted as a draft. Do not use praise/positive-only bodies here.
9. **Separator** — a line of `─` characters, then a blank line, before the next comment (omit after the last comment if you prefer; padding before the next comment is required).

### Example (two comments)

```text
Couldn't open a draft review on GitLab; comments below for you to paste or submit manually.

### 1.

filename: src/handlers/auth.ts
line: 42
actionable: yes
why actionable: Guest sessions can leave `user` null, so this would throw at runtime.

  40 |   const session = await loadSession(req)
  41 |   const user = session.user
  42 | <<< const id = user.id >>>
  43 |   return respond(id)
  44 | }

❓ What happens here if `user` is null, like from a guest session? Would a guard before `user.id` be worth it?

────────────────────────────────────────

### 2.

filename: src/handlers/auth.ts
line: 88
actionable: no

  86 |   } catch (err) {
  87 |     log.warn(err)
  88 | <<<     return null >>>
  89 |   }
  90 | }

💭 Returning null here swallows the failure for callers. Was that intentional, or should it propagate?

────────────────────────────────────────
```
