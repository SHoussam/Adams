---
name: adams-work
description: Worker execution skill for the ADAMS workflow — guides AI coding agents and subagents to safely claim, implement, verify, and complete tasks from prompt.md in parallel using synchronized locking without overwriting each other.
---

# ADAMS Work (Worker / Subagent Execution)

This skill tells a Worker (or subagent) how to execute tasks from an ADAMS `prompt.md` file safely alongside other parallel agents.

The Manager skill (`adams`) creates `prompt.md`. The Worker skill (`adams-work`) executes it.

## Core Rule: Never Edit `prompt.md` Without Locking

Multiple agents may run on the same project at the same time. Direct edits to `prompt.md` cause lost updates and duplicate task claims.

All updates to `prompt.md` MUST go through `scripts/adams-lock.sh`, which enforces mutual exclusion (like Java's `synchronized` block) using an atomic lock and a key lease.

If `scripts/adams-lock.sh` is not in the project root, locate it from the installed ADAMS repository or skill directory and invoke it with `--file ./prompt.md`.

## Worker Lifecycle

```text
Read Context → Claim Task (locked) → Load Skills → Implement → Verify → Complete Task (locked) → Next Task
```

### 1. Read Project Context

Read `prompt.md` (read-only) and any referenced project documentation to understand the project summary, tech stack, and conventions.

Pick a unique agent identifier for this session (for example: `claude-1`, `gemini-worker-2`, `opencode-light`). Use the same identifier consistently for claiming and completing tasks.

### 2. Claim One Task Atomically

Claim the next available `PENDING` task through `scripts/adams-lock.sh`:

```bash
./scripts/adams-lock.sh claim --agent <agent-id>
```

To prefer tasks by complexity order (optional):

```bash
# Strong worker
./scripts/adams-lock.sh claim --agent <agent-id> --priority High,Medium,Low

# Standard worker
./scripts/adams-lock.sh claim --agent <agent-id> --priority Medium,Low,High

# Light worker
./scripts/adams-lock.sh claim --agent <agent-id> --priority Low,Medium,High
```

To claim a specific task ID:

```bash
./scripts/adams-lock.sh claim --agent <agent-id> --task TSK-01
```

Behavior:
- On success (exit code `0`): the script atomically sets the task status to `IN PROGRESS`, records your agent ID and UTC start time, releases the lock, and prints the claimed task summary.
- If no `PENDING` tasks remain (exit code `2`, `NO_PENDING_TASKS`): stop cleanly and report that the queue is empty.
- Never begin implementation until `claim` succeeds.

### 3. Read the Task Prompt and Load Skills

Locate `### Prompt for [TSK-XX]` in `prompt.md`.

Check the `**Skills:**` line:
- If it lists one or more skills (anything other than `none`), find and read each skill's `SKILL.md` before writing code:
  - `.opencode/skills/<name>/SKILL.md`
  - `~/.config/opencode/skills/<name>/SKILL.md`
  - `.claude/skills/<name>/SKILL.md`
  - `~/.claude/skills/<name>/SKILL.md`
  - `.agents/skills/<name>/SKILL.md`
  - `~/.agents/skills/<name>/SKILL.md`
- Follow the loaded skill guidance during implementation.

### 4. Implement Only the Claimed Scope

- Edit actual project files — planning without executing is not allowed.
- Follow the task's steps, constraints, and acceptance criteria.
- Stay strictly within your claimed task's scope. Avoid unrelated refactoring and avoid modifying files actively owned by another `IN PROGRESS` task unless required.
- Preserve existing behavior unless the task explicitly asks to change it.

### 5. Verify Before Completing

Run the verification command specified in the task (or relevant build, test, and lint checks).

- Confirm the changes actually work before marking the task done.
- Do not mark a task `DONE` if tests fail or implementation is partial.

### 6. Mark the Task Complete Atomically

Once verified, mark the task `DONE` through `scripts/adams-lock.sh`:

```bash
./scripts/adams-lock.sh complete --task <TSK-XX> --agent <agent-id>
```

The script acquires the lock, verifies that `<agent-id>` owns `<TSK-XX>`, updates status to `DONE` with the UTC completion time, and releases the lock.

Output a short summary report stating:
- Task ID completed
- Files changed
- Verification run and result

### 7. Manual Synchronized Edits (Key-Lease Mode)

If you must make a custom edit to `prompt.md` (for example, recording a blocker note), never edit the file directly. Acquire a lock key first, read and write through the script using that key, and always release the key when finished:

```bash
KEY=$(./scripts/adams-lock.sh acquire --agent <agent-id>)
./scripts/adams-lock.sh read --key "$KEY" > /tmp/prompt.md
# ... make your edit to /tmp/prompt.md ...
./scripts/adams-lock.sh write --key "$KEY" --input /tmp/prompt.md
./scripts/adams-lock.sh release --key "$KEY"
```

- While you hold `$KEY`, other agents calling `acquire`, `claim`, or `complete` wait automatically until you call `release`.
- Keep the critical section short and always call `release --key "$KEY"` (even if an error occurs).
- If an edit takes longer than 120 seconds, extend your lease with `./scripts/adams-lock.sh renew --key "$KEY" --ttl 120`.

### 8. Continue or Stop

- If you were asked to complete a single task, stop after completing it and reporting your summary.
- Otherwise, loop back to Step 2 and claim the next `PENDING` task until `claim` exits with code `2` (`NO_PENDING_TASKS`).

## Handling Blockers

If you cannot complete a claimed task due to missing requirements, broken dependencies, or external blockers:
- Do NOT mark the task `DONE`.
- Report the blocker, what you completed so far, and what is needed to unblock it clearly in your response.
- Leave the task `IN PROGRESS` (or record the blocker note using Key-Lease Mode) so the Manager or user can inspect it.

## Worker Rules

- Never edit `prompt.md` directly without `scripts/adams-lock.sh`
- Never start working on a task before claiming it
- Never claim more than one task at a time
- Never touch a task that is already `IN PROGRESS` (owned by another agent) or `DONE`
- Never mark a task `DONE` without verifying the result
- Always release lock keys immediately after manual edits
- Report uncertainty and blockers honestly rather than guessing
