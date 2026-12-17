#!/usr/bin/env bash
# test-adams-lock.sh — Concurrency and functional test suite for adams-lock.sh

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LOCK_BIN="${SCRIPT_DIR}/adams-lock.sh"

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

PROMPT="${TMP_DIR}/prompt.md"

pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1" >&2; exit 1; }

create_sample_prompt() {
  cat > "$PROMPT" <<'EOF'
# Test Project — Project Context & Task Tracker

## Status Table

| Task ID | Component / Task Description | Complexity | Skills | Status | Agent | Start Time | Completion Time |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| **TSK-01** | Build auth service | Low | none | PENDING | - | - | - |
| **TSK-02** | Build billing API | High | none | PENDING | - | - | - |
| **TSK-03** | Build dashboard UI | Medium | frontend-design | PENDING | - | - | - |
| **TSK-04** | Add unit tests | Low | none | PENDING | - | - | - |
| **TSK-05** | Optimize queries | High | none | PENDING | - | - | - |
| **TSK-06** | Write docs | Low | none | PENDING | - | - | - |
EOF
}

# 1. Key-based lock lifecycle (acquire -> read/write/reject-bad-key -> release)
create_sample_prompt

[[ "$("$LOCK_BIN" status --file "$PROMPT")" == "UNLOCKED" ]] || fail "expected UNLOCKED initially"

KEY1="$("$LOCK_BIN" acquire --agent agent-A --file "$PROMPT")"
[[ -n "$KEY1" ]] || fail "acquire did not return a key"
"$LOCK_BIN" status --file "$PROMPT" | grep -q "LOCKED (agent=agent-A" || fail "status did not report agent-A"

# Valid key can read
"$LOCK_BIN" read --key "$KEY1" --file "$PROMPT" | grep -q "TSK-01" || fail "read failed with valid key"

# Invalid key is rejected for read, write, release
if "$LOCK_BIN" read --key "wrong_key" --file "$PROMPT" 2>/dev/null; then
  fail "read should have failed with wrong key"
fi
if printf 'hacked\n' | "$LOCK_BIN" write --key "wrong_key" --file "$PROMPT" 2>/dev/null; then
  fail "write should have failed with wrong key"
fi
if "$LOCK_BIN" release --key "wrong_key" --file "$PROMPT" 2>/dev/null; then
  fail "release should have failed with wrong key"
fi

# Valid key can write atomically
UPDATED="${TMP_DIR}/updated.md"
cp "$PROMPT" "$UPDATED"
printf '\n<!-- edited by agent-A -->\n' >> "$UPDATED"
"$LOCK_BIN" write --key "$KEY1" --file "$PROMPT" --input "$UPDATED"
grep -q "edited by agent-A" "$PROMPT" || fail "write did not update file"

"$LOCK_BIN" renew --key "$KEY1" --ttl 60 --file "$PROMPT" >/dev/null
"$LOCK_BIN" release --key "$KEY1" --file "$PROMPT"
[[ "$("$LOCK_BIN" status --file "$PROMPT")" == "UNLOCKED" ]] || fail "expected UNLOCKED after release"
pass "key-based acquire, read, write, renew, reject-bad-key, release"

# 2. Blocking synchronization (Agent B waits until Agent A releases)
KEY_A="$("$LOCK_BIN" acquire --agent agent-A --file "$PROMPT")"
(
  sleep 1
  "$LOCK_BIN" release --key "$KEY_A" --file "$PROMPT"
) &
HOLDER_PID=$!

KEY_B="$("$LOCK_BIN" acquire --agent agent-B --file "$PROMPT" --wait 5)"
wait "$HOLDER_PID"
[[ -n "$KEY_B" && "$KEY_B" != "$KEY_A" ]] || fail "agent-B should receive a new distinct key"
"$LOCK_BIN" release --key "$KEY_B" --file "$PROMPT"
pass "blocking wait until lock is released"

# 3. Stale lock auto-reclaim after TTL expiry
KEY_STALE="$("$LOCK_BIN" acquire --agent crashed-agent --file "$PROMPT" --ttl 1)"
[[ -n "$KEY_STALE" ]] || fail "stale acquire failed"
KEY_RECOVER="$("$LOCK_BIN" acquire --agent recovery-agent --file "$PROMPT" --wait 5)"
[[ -n "$KEY_RECOVER" && "$KEY_RECOVER" != "$KEY_STALE" ]] || fail "stale lock was not reclaimed"
"$LOCK_BIN" release --key "$KEY_RECOVER" --file "$PROMPT"
pass "stale lock TTL auto-reclamation"

# 4. Priority-based claim
create_sample_prompt
OUT_PRIO="$("$LOCK_BIN" claim --agent strong-agent --priority High,Medium,Low --file "$PROMPT")"
echo "$OUT_PRIO" | grep -q "CLAIMED TSK-02" || fail "expected TSK-02 (High) to be claimed first, got: $OUT_PRIO"
pass "priority-based claim selects High before Low"

# 5. Parallel contention test: 8 agents racing for 6 PENDING tasks
create_sample_prompt
RESULTS_DIR="${TMP_DIR}/parallel_claim"
mkdir -p "$RESULTS_DIR"

PIDS=()
for i in 1 2 3 4 5 6 7 8; do
  (
    set +e
    out="$("$LOCK_BIN" claim --agent "worker-${i}" --file "$PROMPT" --wait 15 2>&1)"
    rc=$?
    printf '%s|%s\n' "$rc" "$out" > "${RESULTS_DIR}/worker-${i}.out"
  ) &
  PIDS+=($!)
done

for pid in "${PIDS[@]}"; do
  wait "$pid"
done

SUCCESS_COUNT=0
EMPTY_COUNT=0
CLAIMED_TASKS=()
for i in 1 2 3 4 5 6 7 8; do
  line="$(cat "${RESULTS_DIR}/worker-${i}.out")"
  rc="${line%%|*}"
  msg="${line#*|}"
  if [[ "$rc" == "0" ]]; then
    SUCCESS_COUNT=$((SUCCESS_COUNT + 1))
    tid="$(echo "$msg" | awk '{print $2}')"
    CLAIMED_TASKS+=("$tid")
  elif [[ "$rc" == "2" ]]; then
    EMPTY_COUNT=$((EMPTY_COUNT + 1))
  else
    fail "worker-${i} failed unexpectedly (rc=${rc}): ${msg}"
  fi
done

[[ "$SUCCESS_COUNT" -eq 6 ]] || fail "expected 6 successful claims, got ${SUCCESS_COUNT}"
[[ "$EMPTY_COUNT" -eq 2 ]] || fail "expected 2 NO_PENDING_TASKS exits, got ${EMPTY_COUNT}"

UNIQUE_COUNT="$(printf '%s\n' "${CLAIMED_TASKS[@]}" | sort -u | wc -l | tr -d ' ')"
[[ "$UNIQUE_COUNT" -eq 6 ]] || fail "duplicate task claimed! unique=${UNIQUE_COUNT}, tasks=${CLAIMED_TASKS[*]}"

IN_PROG_COUNT="$("$LOCK_BIN" list --status "IN PROGRESS" --file "$PROMPT" | wc -l | tr -d ' ')"
[[ "$IN_PROG_COUNT" -eq 6 ]] || fail "expected 6 IN PROGRESS rows in prompt.md, got ${IN_PROG_COUNT}"
pass "8 parallel agents claiming 6 tasks: zero duplicates, zero overwrites"

# 6. Wrong-agent complete rejection
OWNER_TSK01="$("$LOCK_BIN" list --file "$PROMPT" | awk -F'\t' '$1=="TSK-01"{print $4}')"
if "$LOCK_BIN" complete --task TSK-01 --agent "impostor-agent" --file "$PROMPT" 2>/dev/null; then
  fail "impostor-agent should not be allowed to complete TSK-01 owned by ${OWNER_TSK01}"
fi
pass "rejects complete from non-owning agent"

# 7. Parallel complete test: all 6 owning agents complete simultaneously
COMP_PIDS=()
for i in 1 2 3 4 5 6 7 8; do
  line="$(cat "${RESULTS_DIR}/worker-${i}.out")"
  rc="${line%%|*}"
  if [[ "$rc" == "0" ]]; then
    msg="${line#*|}"
    tid="$(echo "$msg" | awk '{print $2}')"
    (
      "$LOCK_BIN" complete --task "$tid" --agent "worker-${i}" --file "$PROMPT" --wait 15 >/dev/null
    ) &
    COMP_PIDS+=($!)
  fi
done

for pid in "${COMP_PIDS[@]}"; do
  wait "$pid"
done

DONE_COUNT="$("$LOCK_BIN" list --status "DONE" --file "$PROMPT" | wc -l | tr -d ' ')"
[[ "$DONE_COUNT" -eq 6 ]] || fail "expected 6 DONE rows in prompt.md after parallel complete, got ${DONE_COUNT}"
pass "6 parallel agents completing tasks simultaneously: all 6 DONE, zero overwrites"

echo ""
echo "ALL TESTS PASSED"
