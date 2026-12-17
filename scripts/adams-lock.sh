#!/usr/bin/env bash
# adams-lock.sh — Synchronized lock & atomic task manager for ADAMS prompt.md
#
# Prevents concurrent AI agents from overwriting each other's edits to prompt.md
# (or any shared file). Works like Java's `synchronized` block with a key lease:
#   - Key-based lock mode:  acquire -> read / write / renew -> release
#   - Atomic task mode:     claim / complete / list (auto-acquires & releases lock)
#
# Uses POSIX-atomic `mkdir` locking (works on both Linux and macOS with zero
# external dependencies) and atomic temp-file + `mv` writes.

set -euo pipefail

DEFAULT_FILE="${ADAMS_PROMPT_FILE:-prompt.md}"
DEFAULT_TTL=120
DEFAULT_WAIT=60
POLL_INTERVAL="0.15"

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------

die() {
  echo "error: $*" >&2
  exit 1
}

now_epoch() {
  date +%s
}

now_iso() {
  date -u +"%Y-%m-%dT%H:%M:%SZ"
}

generate_key() {
  if command -v openssl >/dev/null 2>&1; then
    printf 'adams_%s\n' "$(openssl rand -hex 16)"
  elif command -v uuidgen >/dev/null 2>&1; then
    printf 'adams_%s\n' "$(uuidgen | tr '[:upper:]' '[:lower:]' | tr -d '-')"
  elif [[ -r /dev/urandom ]] && command -v od >/dev/null 2>&1; then
    printf 'adams_%s\n' "$(od -An -N16 -tx1 /dev/urandom | tr -d ' \n')"
  else
    printf 'adams_%s_%s_%s\n' "$$" "$RANDOM" "$(date +%s)"
  fi
}

lock_dir_for() {
  printf '%s.adams.lock' "$1"
}

reclaim_dir_for() {
  printf '%s.adams.lock.reclaim' "$1"
}

read_meta_field() {
  local meta_file="$1"
  local field="$2"
  awk -F'=' -v k="$field" '$1 == k { sub(/^[^=]*=/, ""); print; exit }' "$meta_file" 2>/dev/null || true
}

write_meta_atomic() {
  local lock_dir="$1"
  local key="$2"
  local agent="$3"
  local pid="$4"
  local acquired_at="$5"
  local expires_at="$6"
  local ttl="$7"

  local tmp_meta
  tmp_meta="$(mktemp "${lock_dir}/.meta.XXXXXX")"
  {
    printf 'KEY=%s\n' "$key"
    printf 'AGENT=%s\n' "$agent"
    printf 'PID=%s\n' "$pid"
    printf 'ACQUIRED_AT=%s\n' "$acquired_at"
    printf 'EXPIRES_AT=%s\n' "$expires_at"
    printf 'TTL=%s\n' "$ttl"
  } > "$tmp_meta"
  mv -f "$tmp_meta" "${lock_dir}/meta"
}

dir_mtime_epoch() {
  local path="$1"
  if stat -c %Y "$path" >/dev/null 2>&1; then
    stat -c %Y "$path"
  else
    stat -f %m "$path"
  fi
}

try_reclaim_stale_lock() {
  local lock_dir="$1"
  local reclaim_dir="$2"
  local now
  now="$(now_epoch)"

  # Only one contender may inspect & remove a stale lock at a time.
  if ! mkdir "$reclaim_dir" 2>/dev/null; then
    # Clean up abandoned reclaim dir if older than 10 seconds.
    if [[ -d "$reclaim_dir" ]]; then
      local rmtime
      rmtime="$(dir_mtime_epoch "$reclaim_dir" 2>/dev/null || echo "$now")"
      if (( now - rmtime > 10 )); then
        rm -rf "$reclaim_dir" 2>/dev/null || true
      fi
    fi
    return 1
  fi

  local reclaimed=1
  if [[ -d "$lock_dir" ]]; then
    local meta="${lock_dir}/meta"
    if [[ -f "$meta" ]]; then
      local expires_at
      expires_at="$(read_meta_field "$meta" "EXPIRES_AT")"
      if [[ -n "$expires_at" ]] && (( now >= expires_at )); then
        rm -rf "$lock_dir"
        reclaimed=0
      fi
    else
      # Lock dir exists without meta file; only reclaim if older than 5s
      # (avoids racing with an agent that just ran mkdir milliseconds ago).
      local lmtime
      lmtime="$(dir_mtime_epoch "$lock_dir" 2>/dev/null || echo "$now")"
      if (( now - lmtime >= 5 )); then
        rm -rf "$lock_dir"
        reclaimed=0
      fi
    fi
  fi

  rmdir "$reclaim_dir" 2>/dev/null || rm -rf "$reclaim_dir" 2>/dev/null || true
  return "$reclaimed"
}

# Acquire lock on target file; sets REPLY_KEY to the generated key.
acquire_lock_internal() {
  local target_file="$1"
  local agent="$2"
  local ttl="$3"
  local wait_sec="$4"

  local lock_dir reclaim_dir deadline now
  lock_dir="$(lock_dir_for "$target_file")"
  reclaim_dir="$(reclaim_dir_for "$target_file")"
  now="$(now_epoch)"
  deadline=$(( now + wait_sec ))

  # Ensure parent directory exists
  local parent_dir
  parent_dir="$(dirname "$target_file")"
  [[ -d "$parent_dir" ]] || die "parent directory does not exist: $parent_dir"

  while true; do
    if mkdir "$lock_dir" 2>/dev/null; then
      local key acquired_at expires_at
      key="$(generate_key)"
      acquired_at="$(now_epoch)"
      expires_at=$(( acquired_at + ttl ))
      write_meta_atomic "$lock_dir" "$key" "$agent" "$$" "$acquired_at" "$expires_at" "$ttl"
      REPLY_KEY="$key"
      return 0
    fi

    # Lock is held — check if it is stale and can be reclaimed.
    try_reclaim_stale_lock "$lock_dir" "$reclaim_dir" && continue

    now="$(now_epoch)"
    if (( now >= deadline )); then
      local holder="unknown"
      if [[ -f "${lock_dir}/meta" ]]; then
        holder="$(read_meta_field "${lock_dir}/meta" "AGENT")"
      fi
      die "timed out after ${wait_sec}s waiting for lock on '${target_file}' (held by: ${holder})"
    fi

    sleep "$POLL_INTERVAL"
  done
}

verify_key_internal() {
  local target_file="$1"
  local key="$2"

  [[ -n "$key" ]] || die "missing --key"

  local lock_dir meta
  lock_dir="$(lock_dir_for "$target_file")"
  meta="${lock_dir}/meta"

  [[ -d "$lock_dir" && -f "$meta" ]] || die "no active lock on '${target_file}'"

  local stored_key expires_at now
  stored_key="$(read_meta_field "$meta" "KEY")"
  expires_at="$(read_meta_field "$meta" "EXPIRES_AT")"
  now="$(now_epoch)"

  if [[ "$stored_key" != "$key" ]]; then
    local holder
    holder="$(read_meta_field "$meta" "AGENT")"
    die "invalid key for '${target_file}' (lock is currently held by: ${holder})"
  fi

  if [[ -n "$expires_at" ]] && (( now >= expires_at )); then
    die "lock key has expired for '${target_file}' — acquire a new key before editing"
  fi
}

release_lock_internal() {
  local target_file="$1"
  local key="$2"

  verify_key_internal "$target_file" "$key"
  local lock_dir
  lock_dir="$(lock_dir_for "$target_file")"
  rm -rf "$lock_dir"
}

write_file_atomic() {
  local target_file="$1"
  local src_file="$2"
  local parent_dir tmp_file
  parent_dir="$(dirname "$target_file")"
  tmp_file="$(mktemp "${parent_dir}/.adams-write.XXXXXX")"
  if [[ -n "$src_file" ]]; then
    cat "$src_file" > "$tmp_file"
  else
    cat > "$tmp_file"
  fi
  mv -f "$tmp_file" "$target_file"
}

# ---------------------------------------------------------------------------
# Subcommands
# ---------------------------------------------------------------------------

cmd_acquire() {
  local file="$DEFAULT_FILE"
  local agent=""
  local ttl="$DEFAULT_TTL"
  local wait_sec="$DEFAULT_WAIT"

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --file|-f) file="$2"; shift 2 ;;
      --agent|-a) agent="$2"; shift 2 ;;
      --ttl) ttl="$2"; shift 2 ;;
      --wait|-w) wait_sec="$2"; shift 2 ;;
      *) die "unknown option for acquire: $1" ;;
    esac
  done

  [[ -n "$agent" ]] || die "acquire requires --agent <name>"
  acquire_lock_internal "$file" "$agent" "$ttl" "$wait_sec"
  printf '%s\n' "$REPLY_KEY"
}

cmd_release() {
  local file="$DEFAULT_FILE"
  local key=""

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --file|-f) file="$2"; shift 2 ;;
      --key|-k) key="$2"; shift 2 ;;
      *) die "unknown option for release: $1" ;;
    esac
  done

  release_lock_internal "$file" "$key"
}

cmd_renew() {
  local file="$DEFAULT_FILE"
  local key=""
  local ttl="$DEFAULT_TTL"

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --file|-f) file="$2"; shift 2 ;;
      --key|-k) key="$2"; shift 2 ;;
      --ttl) ttl="$2"; shift 2 ;;
      *) die "unknown option for renew: $1" ;;
    esac
  done

  verify_key_internal "$file" "$key"
  local lock_dir meta agent pid acquired_at now expires_at
  lock_dir="$(lock_dir_for "$file")"
  meta="${lock_dir}/meta"
  agent="$(read_meta_field "$meta" "AGENT")"
  pid="$(read_meta_field "$meta" "PID")"
  acquired_at="$(read_meta_field "$meta" "ACQUIRED_AT")"
  now="$(now_epoch)"
  expires_at=$(( now + ttl ))
  write_meta_atomic "$lock_dir" "$key" "$agent" "$pid" "$acquired_at" "$expires_at" "$ttl"
  echo "renewed lock on '${file}' for ${ttl}s (agent: ${agent})"
}

cmd_read() {
  local file="$DEFAULT_FILE"
  local key=""

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --file|-f) file="$2"; shift 2 ;;
      --key|-k) key="$2"; shift 2 ;;
      *) die "unknown option for read: $1" ;;
    esac
  done

  verify_key_internal "$file" "$key"
  [[ -f "$file" ]] || die "file not found: $file"
  cat "$file"
}

cmd_write() {
  local file="$DEFAULT_FILE"
  local key=""
  local input_file=""

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --file|-f) file="$2"; shift 2 ;;
      --key|-k) key="$2"; shift 2 ;;
      --input|-i) input_file="$2"; shift 2 ;;
      *) die "unknown option for write: $1" ;;
    esac
  done

  verify_key_internal "$file" "$key"
  if [[ -n "$input_file" && ! -f "$input_file" ]]; then
    die "input file not found: $input_file"
  fi
  write_file_atomic "$file" "$input_file"
}

cmd_status() {
  local file="$DEFAULT_FILE"

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --file|-f) file="$2"; shift 2 ;;
      *) die "unknown option for status: $1" ;;
    esac
  done

  local lock_dir meta
  lock_dir="$(lock_dir_for "$file")"
  meta="${lock_dir}/meta"

  if [[ ! -d "$lock_dir" ]]; then
    echo "UNLOCKED"
    return 0
  fi

  if [[ ! -f "$meta" ]]; then
    echo "LOCKED (initializing)"
    return 0
  fi

  local agent acquired_at expires_at now remaining
  agent="$(read_meta_field "$meta" "AGENT")"
  acquired_at="$(read_meta_field "$meta" "ACQUIRED_AT")"
  expires_at="$(read_meta_field "$meta" "EXPIRES_AT")"
  now="$(now_epoch)"
  remaining=$(( expires_at - now ))

  if (( remaining <= 0 )); then
    echo "STALE (agent=${agent}, expired $(( -remaining ))s ago)"
  else
    echo "LOCKED (agent=${agent}, expires_in=${remaining}s)"
  fi
}

cmd_force_unlock() {
  local file="$DEFAULT_FILE"

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --file|-f) file="$2"; shift 2 ;;
      *) die "unknown option for force-unlock: $1" ;;
    esac
  done

  local lock_dir reclaim_dir
  lock_dir="$(lock_dir_for "$file")"
  reclaim_dir="$(reclaim_dir_for "$file")"
  rm -rf "$lock_dir" "$reclaim_dir"
  echo "force-unlocked '${file}'"
}

cmd_claim() {
  local file="$DEFAULT_FILE"
  local agent=""
  local task_id=""
  local priority=""
  local wait_sec="$DEFAULT_WAIT"
  local ttl="$DEFAULT_TTL"

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --file|-f) file="$2"; shift 2 ;;
      --agent|-a) agent="$2"; shift 2 ;;
      --task|-t) task_id="$2"; shift 2 ;;
      --priority|-p) priority="$2"; shift 2 ;;
      --wait|-w) wait_sec="$2"; shift 2 ;;
      --ttl) ttl="$2"; shift 2 ;;
      *) die "unknown option for claim: $1" ;;
    esac
  done

  [[ -n "$agent" ]] || die "claim requires --agent <name>"
  [[ -f "$file" ]] || die "file not found: $file"

  acquire_lock_internal "$file" "$agent" "$ttl" "$wait_sec"
  local lock_key="$REPLY_KEY"
  trap 'release_lock_internal "$file" "$lock_key" 2>/dev/null || true' EXIT

  local ts parent_dir tmp_out tmp_res
  ts="$(now_iso)"
  parent_dir="$(dirname "$file")"
  tmp_out="$(mktemp "${parent_dir}/.adams-claim.XXXXXX")"
  tmp_res="$(mktemp "${parent_dir}/.adams-res.XXXXXX")"

  awk -F'|' -v OFS='|' \
      -v agent="$agent" \
      -v req_task="$task_id" \
      -v prio_str="$priority" \
      -v ts="$ts" \
      -v res_file="$tmp_res" '
    function trim(s) {
      gsub(/^[[:space:]]+|[[:space:]]+$/, "", s)
      return s
    }
    function clean_id(s) {
      s = trim(s)
      gsub(/\*/, "", s)
      return s
    }
    {
      lines[NR] = $0
      if (NF >= 9 && $1 ~ /^[[:space:]]*$/) {
        id = clean_id($2)
        status = trim($6)
        comp = trim($4)
        if (id ~ /^[A-Za-z]+-[0-9]+$/) {
          row_id[NR] = id
          row_status[NR] = status
          row_comp[NR] = comp
          row_desc[NR] = trim($3)
          row_skills[NR] = trim($5)
          row_agent[NR] = trim($7)
          task_rows[++n_rows] = NR
        }
      }
    }
    END {
      chosen = 0
      if (req_task != "") {
        for (i = 1; i <= n_rows; i++) {
          r = task_rows[i]
          if (row_id[r] == req_task) {
            if (row_status[r] == "PENDING") {
              chosen = r
            } else {
              print "CONFLICT|" row_id[r] "|" row_status[r] "|" row_agent[r] > res_file
              exit 0
            }
            break
          }
        }
        if (chosen == 0) {
          print "NOT_FOUND|" req_task > res_file
          exit 0
        }
      } else if (prio_str != "") {
        n_p = split(prio_str, prios, ",")
        for (p = 1; p <= n_p && chosen == 0; p++) {
          want = tolower(trim(prios[p]))
          for (i = 1; i <= n_rows; i++) {
            r = task_rows[i]
            if (row_status[r] == "PENDING" && tolower(row_comp[r]) == want) {
              chosen = r
              break
            }
          }
        }
        # Fallback to any remaining PENDING task if priority list did not match
        if (chosen == 0) {
          for (i = 1; i <= n_rows; i++) {
            r = task_rows[i]
            if (row_status[r] == "PENDING") {
              chosen = r
              break
            }
          }
        }
      } else {
        for (i = 1; i <= n_rows; i++) {
          r = task_rows[i]
          if (row_status[r] == "PENDING") {
            chosen = r
            break
          }
        }
      }

      if (chosen == 0) {
        print "NONE" > res_file
        exit 0
      }

      # Update chosen row
      n_fields = split(lines[chosen], f, "|")
      f[6] = " IN PROGRESS "
      f[7] = " " agent " "
      f[8] = " " ts " "
      rebuilt = f[1]
      for (k = 2; k <= n_fields; k++) {
        rebuilt = rebuilt "|" f[k]
      }
      lines[chosen] = rebuilt

      for (i = 1; i <= NR; i++) {
        print lines[i]
      }
      print "OK|" row_id[chosen] "|" row_comp[chosen] "|" row_skills[chosen] "|" row_desc[chosen] > res_file
    }
  ' "$file" > "$tmp_out"

  local res
  res="$(cat "$tmp_res")"
  rm -f "$tmp_res"

  local code="${res%%|*}"
  case "$code" in
    OK)
      mv -f "$tmp_out" "$file"
      release_lock_internal "$file" "$lock_key"
      trap - EXIT
      IFS='|' read -r _ cid ccomp cskills cdesc <<< "$res"
      printf 'CLAIMED %s | Complexity: %s | Skills: %s | %s\n' "$cid" "$ccomp" "$cskills" "$cdesc"
      ;;
    NONE)
      rm -f "$tmp_out"
      release_lock_internal "$file" "$lock_key"
      trap - EXIT
      echo "NO_PENDING_TASKS" >&2
      exit 2
      ;;
    CONFLICT)
      rm -f "$tmp_out"
      release_lock_internal "$file" "$lock_key"
      trap - EXIT
      IFS='|' read -r _ cid cstatus cowner <<< "$res"
      die "task ${cid} is not PENDING (status: ${cstatus}, agent: ${cowner})"
      ;;
    NOT_FOUND)
      rm -f "$tmp_out"
      release_lock_internal "$file" "$lock_key"
      trap - EXIT
      die "task '${task_id}' not found in ${file}"
      ;;
    *)
      rm -f "$tmp_out"
      release_lock_internal "$file" "$lock_key"
      trap - EXIT
      die "unexpected error while claiming task"
      ;;
  esac
}

cmd_complete() {
  local file="$DEFAULT_FILE"
  local agent=""
  local task_id=""
  local force=0
  local wait_sec="$DEFAULT_WAIT"
  local ttl="$DEFAULT_TTL"

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --file|-f) file="$2"; shift 2 ;;
      --agent|-a) agent="$2"; shift 2 ;;
      --task|-t) task_id="$2"; shift 2 ;;
      --force) force=1; shift 1 ;;
      --wait|-w) wait_sec="$2"; shift 2 ;;
      --ttl) ttl="$2"; shift 2 ;;
      *) die "unknown option for complete: $1" ;;
    esac
  done

  [[ -n "$task_id" ]] || die "complete requires --task <TSK-XX>"
  [[ -n "$agent" ]] || die "complete requires --agent <name>"
  [[ -f "$file" ]] || die "file not found: $file"

  acquire_lock_internal "$file" "$agent" "$ttl" "$wait_sec"
  local lock_key="$REPLY_KEY"
  trap 'release_lock_internal "$file" "$lock_key" 2>/dev/null || true' EXIT

  local ts parent_dir tmp_out tmp_res
  ts="$(now_iso)"
  parent_dir="$(dirname "$file")"
  tmp_out="$(mktemp "${parent_dir}/.adams-complete.XXXXXX")"
  tmp_res="$(mktemp "${parent_dir}/.adams-res.XXXXXX")"

  awk -F'|' -v OFS='|' \
      -v agent="$agent" \
      -v req_task="$task_id" \
      -v force="$force" \
      -v ts="$ts" \
      -v res_file="$tmp_res" '
    function trim(s) {
      gsub(/^[[:space:]]+|[[:space:]]+$/, "", s)
      return s
    }
    function clean_id(s) {
      s = trim(s)
      gsub(/\*/, "", s)
      return s
    }
    {
      lines[NR] = $0
      if (NF >= 9 && $1 ~ /^[[:space:]]*$/) {
        id = clean_id($2)
        if (id == req_task) {
          found = NR
          cur_status = trim($6)
          cur_agent = trim($7)
        }
      }
    }
    END {
      if (!found) {
        print "NOT_FOUND|" req_task > res_file
        exit 0
      }
      if (cur_status != "IN PROGRESS" && force != 1) {
        print "BAD_STATUS|" req_task "|" cur_status > res_file
        exit 0
      }
      if (cur_agent != agent && force != 1) {
        print "WRONG_AGENT|" req_task "|" cur_agent > res_file
        exit 0
      }

      n_fields = split(lines[found], f, "|")
      f[6] = " DONE "
      f[9] = " " ts " "
      rebuilt = f[1]
      for (k = 2; k <= n_fields; k++) {
        rebuilt = rebuilt "|" f[k]
      }
      lines[found] = rebuilt

      for (i = 1; i <= NR; i++) {
        print lines[i]
      }
      print "OK|" req_task > res_file
    }
  ' "$file" > "$tmp_out"

  local res
  res="$(cat "$tmp_res")"
  rm -f "$tmp_res"

  local code="${res%%|*}"
  case "$code" in
    OK)
      mv -f "$tmp_out" "$file"
      release_lock_internal "$file" "$lock_key"
      trap - EXIT
      printf 'COMPLETED %s | Agent: %s | At: %s\n' "$task_id" "$agent" "$ts"
      ;;
    NOT_FOUND)
      rm -f "$tmp_out"
      release_lock_internal "$file" "$lock_key"
      trap - EXIT
      die "task '${task_id}' not found in ${file}"
      ;;
    BAD_STATUS)
      rm -f "$tmp_out"
      release_lock_internal "$file" "$lock_key"
      trap - EXIT
      IFS='|' read -r _ cid cstatus <<< "$res"
      die "task ${cid} cannot be completed from status '${cstatus}' (must be IN PROGRESS; use --force to override)"
      ;;
    WRONG_AGENT)
      rm -f "$tmp_out"
      release_lock_internal "$file" "$lock_key"
      trap - EXIT
      IFS='|' read -r _ cid cowner <<< "$res"
      die "task ${cid} is owned by '${cowner}', not '${agent}' (use --force to override)"
      ;;
    *)
      rm -f "$tmp_out"
      release_lock_internal "$file" "$lock_key"
      trap - EXIT
      die "unexpected error while completing task"
      ;;
  esac
}

cmd_list() {
  local file="$DEFAULT_FILE"
  local filter_status=""

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --file|-f) file="$2"; shift 2 ;;
      --status|-s) filter_status="$2"; shift 2 ;;
      *) die "unknown option for list: $1" ;;
    esac
  done

  [[ -f "$file" ]] || die "file not found: $file"

  awk -F'|' -v filter="$filter_status" '
    function trim(s) {
      gsub(/^[[:space:]]+|[[:space:]]+$/, "", s)
      return s
    }
    function clean_id(s) {
      s = trim(s)
      gsub(/\*/, "", s)
      return s
    }
    NF >= 9 && $1 ~ /^[[:space:]]*$/ {
      id = clean_id($2)
      if (id ~ /^[A-Za-z]+-[0-9]+$/) {
        st = trim($6)
        if (filter == "" || tolower(st) == tolower(filter)) {
          printf "%s\t%s\t%s\t%s\t%s\n", id, trim($4), st, trim($7), trim($3)
        }
      }
    }
  ' "$file"
}

usage() {
  cat <<'EOF'
Usage: adams-lock.sh <command> [options]

Synchronized access & atomic task management for ADAMS prompt.md.

Key-Based Lock Commands (synchronized critical section):
  acquire   --agent <id> [--file <path>] [--ttl <sec>] [--wait <sec>]
            Blocks until lock is free, acquires it, and prints a unique key.

  read      --key <key> [--file <path>]
            Verifies key ownership and prints the target file to stdout.

  write     --key <key> [--file <path>] [--input <src_file>]
            Verifies key ownership and atomically replaces the target file
            from --input or stdin.

  renew     --key <key> [--ttl <sec>] [--file <path>]
            Extends the lock lease TTL for the current key holder.

  release   --key <key> [--file <path>]
            Verifies key ownership and releases the lock for the next agent.

  status    [--file <path>]
            Shows whether the file is UNLOCKED, LOCKED, or STALE.

  force-unlock [--file <path>]
            Emergency override to clear a stuck lock.

Atomic Task Commands (auto-acquire & auto-release lock):
  claim     --agent <id> [--task <TSK-XX>] [--priority High,Medium,Low]
            [--file <path>] [--wait <sec>] [--ttl <sec>]
            Atomically claims the next PENDING task (or specific --task),
            marking it IN PROGRESS with agent name and UTC timestamp.
            Exits with code 2 if no PENDING tasks remain.

  complete  --task <TSK-XX> --agent <id> [--force] [--file <path>]
            [--wait <sec>] [--ttl <sec>]
            Atomically marks an IN PROGRESS task as DONE with completion time.

  list      [--status PENDING|IN PROGRESS|DONE] [--file <path>]
            Lists tasks from the Status Table.

Environment:
  ADAMS_PROMPT_FILE   Default target file (default: prompt.md)
EOF
}

# ---------------------------------------------------------------------------
# Entrypoint
# ---------------------------------------------------------------------------

main() {
  if [[ $# -lt 1 ]]; then
    usage
    exit 1
  fi

  local cmd="$1"
  shift

  case "$cmd" in
    acquire)      cmd_acquire "$@" ;;
    release)      cmd_release "$@" ;;
    renew)        cmd_renew "$@" ;;
    read)         cmd_read "$@" ;;
    write)        cmd_write "$@" ;;
    status)       cmd_status "$@" ;;
    force-unlock) cmd_force_unlock "$@" ;;
    claim)        cmd_claim "$@" ;;
    complete)     cmd_complete "$@" ;;
    list)         cmd_list "$@" ;;
    -h|--help|help) usage ;;
    *) die "unknown command: $cmd (run with --help)" ;;
  esac
}

main "$@"
