#!/bin/sh
# Test suite for ModelRouting's harness detector. Dependency-free apart from bun.
# Run: sh tests/harness.test.sh
set -u

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TOOL="$REPO_ROOT/stow/ModelRouting/Tools/harness"
TESTS_RUN=0
TESTS_FAILED=0

pass() { TESTS_RUN=$((TESTS_RUN + 1)); printf "  ok   %s\n" "$1"; }
fail() {
    TESTS_RUN=$((TESTS_RUN + 1))
    TESTS_FAILED=$((TESTS_FAILED + 1))
    printf "  FAIL %s\n" "$1"
    printf "       %s\n" "$2"
}

assert_eq() {
    # assert_eq <name> <expected> <actual>
    if [ "$2" = "$3" ]; then pass "$1"; else fail "$1" "expected [$2] got [$3]"; fi
}

assert_not_contains() {
    # assert_not_contains <name> <needle> <haystack>
    case "$3" in
        *"$2"*) fail "$1" "did not expect [$2] in [$3]" ;;
        *) pass "$1" ;;
    esac
}

# Runs the detector in an otherwise empty environment plus the given VAR=value
# pairs, so the real session's markers can never leak into a case.
detect() {
    env -i PATH="$PATH" HOME="$HOME" "$@" "$TOOL" 2>&1
}

if ! command -v bun >/dev/null 2>&1; then
    printf "  skip bun is not installed\n"
    exit 0
fi

# ---- tests ----

test_unknown_when_no_markers() {
    assert_eq "no markers -> unknown" \
        '{"harness":"unknown","evidence":[],"ambiguous":[]}' \
        "$(detect)"
}

test_single_markers() {
    assert_eq "CURSOR_AGENT -> cursor" \
        '{"harness":"cursor","evidence":["CURSOR_AGENT"],"ambiguous":[]}' \
        "$(detect CURSOR_AGENT=1)"
    assert_eq "GROK_SESSION_ID -> cursor" \
        '{"harness":"cursor","evidence":["GROK_SESSION_ID"],"ambiguous":[]}' \
        "$(detect GROK_SESSION_ID=x)"
    assert_eq "COPILOT_CLI -> copilot-cli" \
        '{"harness":"copilot-cli","evidence":["COPILOT_CLI"],"ambiguous":[]}' \
        "$(detect COPILOT_CLI=1)"
    assert_eq "CODEX_THREAD_ID -> codex" \
        '{"harness":"codex","evidence":["CODEX_THREAD_ID"],"ambiguous":[]}' \
        "$(detect CODEX_THREAD_ID=x)"
    assert_eq "CLAUDECODE -> claude-code" \
        '{"harness":"claude-code","evidence":["CLAUDECODE"],"ambiguous":[]}' \
        "$(detect CLAUDECODE=1)"
    assert_eq "OPENCODE -> opencode" \
        '{"harness":"opencode","evidence":["OPENCODE"],"ambiguous":[]}' \
        "$(detect OPENCODE=1)"
    assert_eq "GEMINI_CLI -> gemini-cli" \
        '{"harness":"gemini-cli","evidence":["GEMINI_CLI"],"ambiguous":[]}' \
        "$(detect GEMINI_CLI=1)"
    assert_eq "PI_CODING_AGENT -> pi" \
        '{"harness":"pi","evidence":["PI_CODING_AGENT"],"ambiguous":[]}' \
        "$(detect PI_CODING_AGENT=true)"
}

test_evidence_lists_every_marker_of_the_winner() {
    assert_eq "all cursor markers reported" \
        '{"harness":"cursor","evidence":["CURSOR_AGENT","CURSOR_CONVERSATION_ID"],"ambiguous":[]}' \
        "$(detect CURSOR_CONVERSATION_ID=c CURSOR_AGENT=1)"
}

test_copilot_beats_inherited_claude_marker() {
    assert_eq "COPILOT_CLI + CLAUDECODE -> copilot-cli, claude-code ambiguous" \
        '{"harness":"copilot-cli","evidence":["COPILOT_CLI"],"ambiguous":["claude-code"]}' \
        "$(detect CLAUDECODE=1 COPILOT_CLI=1)"
}

test_cursor_beats_ide_inherited_claude_marker() {
    assert_eq "CURSOR_AGENT + CLAUDECODE -> cursor" \
        '{"harness":"cursor","evidence":["CURSOR_AGENT"],"ambiguous":["claude-code"]}' \
        "$(detect CLAUDECODE=1 CURSOR_AGENT=1)"
}

# CLAUDE_CODE_CHILD_SESSION and CODEX_CI are set only on commands the harness
# itself launches, so they identify the innermost harness even when an outer
# harness's marker was inherited.
test_innermost_harness_wins_on_strong_markers() {
    assert_eq "CLAUDE_CODE_CHILD_SESSION beats inherited CURSOR_AGENT" \
        '{"harness":"claude-code","evidence":["CLAUDE_CODE_CHILD_SESSION"],"ambiguous":["cursor"]}' \
        "$(detect CURSOR_AGENT=1 CLAUDE_CODE_CHILD_SESSION=1)"
    assert_eq "CODEX_CI beats inherited CLAUDECODE" \
        '{"harness":"codex","evidence":["CODEX_CI"],"ambiguous":["claude-code"]}' \
        "$(detect CLAUDECODE=1 CODEX_CI=1)"
}

test_ai_agent_is_a_last_resort() {
    assert_eq "AI_AGENT claude-code_<version> prefix -> claude-code" \
        '{"harness":"claude-code","evidence":["AI_AGENT"],"ambiguous":[]}' \
        "$(detect AI_AGENT=claude-code_2-1-337_agent)"
    assert_eq "AI_AGENT=opencode -> opencode" \
        '{"harness":"opencode","evidence":["AI_AGENT"],"ambiguous":[]}' \
        "$(detect AI_AGENT=opencode)"
    assert_eq "AI_AGENT=github-copilot-cli -> copilot-cli" \
        '{"harness":"copilot-cli","evidence":["AI_AGENT"],"ambiguous":[]}' \
        "$(detect AI_AGENT=github-copilot-cli)"
    assert_eq "unrecognised AI_AGENT -> unknown" \
        '{"harness":"unknown","evidence":[],"ambiguous":[]}' \
        "$(detect AI_AGENT=somethingnew)"
    assert_eq "AI_AGENT that merely starts with a harness name -> unknown" \
        '{"harness":"unknown","evidence":[],"ambiguous":[]}' \
        "$(detect AI_AGENT=pipeline-runner)"
    assert_eq "a specific marker beats AI_AGENT" \
        '{"harness":"cursor","evidence":["CURSOR_AGENT"],"ambiguous":[]}' \
        "$(detect AI_AGENT=opencode CURSOR_AGENT=1)"
}

test_values_are_never_printed() {
    out="$(detect CURSOR_AGENT=sekrit-value-123 AI_AGENT=sekrit-value-456)"
    assert_not_contains "marker values stay out of the output (specific)" "sekrit-value-123" "$out"
    assert_not_contains "marker values stay out of the output (AI_AGENT)" "sekrit-value-456" "$out"
}

test_empty_marker_is_ignored() {
    assert_eq "an empty marker is not a marker" \
        '{"harness":"unknown","evidence":[],"ambiguous":[]}' \
        "$(detect CURSOR_AGENT=)"
}

test_unknown_when_no_markers
test_single_markers
test_evidence_lists_every_marker_of_the_winner
test_copilot_beats_inherited_claude_marker
test_cursor_beats_ide_inherited_claude_marker
test_innermost_harness_wins_on_strong_markers
test_ai_agent_is_a_last_resort
test_values_are_never_printed
test_empty_marker_is_ignored

printf "\n%d run, %d failed\n" "$TESTS_RUN" "$TESTS_FAILED"
[ "$TESTS_FAILED" -eq 0 ]
