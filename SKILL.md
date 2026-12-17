---
name: adams
description: Autonomous Diagnostic and Agentic Management System — a reusable workflow for coordinating AI coding agents through diagnosis, planning, and task creation. Use when organizing multi-agent work, breaking down projects into tasks, or creating structured execution plans.
---

# ADAMS

A workflow for organizing AI-assisted software work. The Manager (`adams` skill) understands the project, diagnoses what needs to happen, and produces a structured `prompt.md` with tasks. Workers (`adams-work` skill in `skills/adams-work/SKILL.md`) then claim and execute those tasks safely in parallel using `scripts/adams-lock.sh`.

The workflow stops once `prompt.md` is created and ready for workers.

## Ground your work in the project's current state

Before planning, read the project's actual state: source files, tests, configuration, documentation, and any existing issues. Do not rely on assumptions from earlier work when newer evidence exists.

Identify the objective clearly before creating tasks. If the brief does not specify what "done" looks like, define it yourself and confirm with the user.

## Skill discovery

Before creating tasks, scan recognized skill directories and build a list of available skills with their names and descriptions.

Skill directories:

```
.opencode/skills/<name>/SKILL.md
~/.config/opencode/skills/<name>/SKILL.md
.claude/skills/<name>/SKILL.md
~/.claude/skills/<name>/SKILL.md
.agents/skills/<name>/SKILL.md
~/.agents/skills/<name>/SKILL.md
```

Read each SKILL.md frontmatter to get the `name` and `description`. When creating tasks, match task content against skill descriptions and attach relevant skill names to each task. If no skill matches, use `none`.

Matching heuristics:
- UI/visual/design tasks → `frontend-design`
- Social coding/vit tasks → `using-vit`
- Skill validation tasks → `skill-validator`
- Project-specific skills → match by description keywords
- No relevant skill → `none`

## Workflow

The workflow follows one cycle:

```
Understand → Diagnose → Plan → Create prompt.md → Stop
```

The Manager produces a structured execution plan. Workers pick it up from there.

## Manager

The Manager coordinates and reasons. It understands the project, diagnoses what needs to happen, and creates the execution plan.

Responsibilities:
- Understand the project's objective and current state
- Inspect relevant context: code, tests, docs, configuration
- Diagnose concrete problems or unfinished work
- Discover available skills and attach relevant ones to tasks
- Create bounded, actionable tasks with clear scope
- Assign complexity: High, Medium, or Low
- Write `prompt.md` with project context, instructions, and task tracker

Rules:
- State before assumptions — use current project evidence
- Planning before execution — understand before creating tasks
- Focused work — specific, scoped tasks, not vague directives
- Explicit state — everything visible through `prompt.md`
- Synchronized edits — when updating an existing `prompt.md` while workers may be active, acquire a lock key via `scripts/adams-lock.sh` before reading/writing and release it when done

## Worker

The Worker implements. It reads `prompt.md`, claims tasks atomically through `scripts/adams-lock.sh`, and executes.

Responsibilities:
- Read `prompt.md`
- Claim an available PENDING task atomically using `scripts/adams-lock.sh claim --agent <agent-id>` (optionally with `--priority High,Medium,Low`)
- If manual edits to `prompt.md` are needed, acquire a lock key first (`acquire`), perform `read`/`write` with `--key`, and always `release` the key when finished
- If the task lists Skills, read each referenced SKILL.md before implementation
- Follow the skill guidance during implementation
- Implement only the requested scope
- Verify the result when practical
- Mark DONE atomically using `scripts/adams-lock.sh complete --task <TSK-XX> --agent <agent-id>` only when genuinely complete
- Report blockers, uncertainty, and partial completion honestly
- Look for additional available work after finishing

Rules:
- Never edit `prompt.md` directly without holding a valid lock key or using an atomic `adams-lock.sh` command
- Never work on a task marked IN PROGRESS or DONE
- Never begin implementation before claiming the task
- Always release your lock key immediately after finishing a manual `read`/`write` critical section
- Preserve existing behavior unless change is required
- Avoid unrelated refactoring
- Report uncertainty rather than guessing

## Synchronized Lock Protocol (`scripts/adams-lock.sh`)

To prevent concurrent agents from overwriting each other's updates to `prompt.md` (lost updates or duplicate claims), all writes to `prompt.md` go through `scripts/adams-lock.sh`. It works like Java's `synchronized` block with a key lease and automatic stale-lock TTL expiry:

1. **Atomic task commands (recommended for Workers):**
   - Claim next available task:
     ```bash
     ./scripts/adams-lock.sh claim --agent <agent-id> [--priority High,Medium,Low]
     ```
   - Mark task complete:
     ```bash
     ./scripts/adams-lock.sh complete --task <TSK-XX> --agent <agent-id>
     ```
   - List tasks:
     ```bash
     ./scripts/adams-lock.sh list [--status PENDING]
     ```
2. **Key-based critical section (for Manager or custom edits):**
   - Acquire the lock and receive an exclusive key (blocks until free):
     ```bash
     KEY=$(./scripts/adams-lock.sh acquire --agent <agent-id>)
     ```
   - Read and atomically write while holding the key:
     ```bash
     ./scripts/adams-lock.sh read --key "$KEY" > /tmp/prompt.md
     # ... edit /tmp/prompt.md ...
     ./scripts/adams-lock.sh write --key "$KEY" --input /tmp/prompt.md
     ```
   - Release the lock so the next waiting agent can enter:
     ```bash
     ./scripts/adams-lock.sh release --key "$KEY"
     ```
   - Check lock state or extend lease if needed: `status`, `renew --key "$KEY" --ttl 120`, `force-unlock`.

## Task model

Every task has:
- Task ID (TSK-01, TSK-02, ...)
- Description
- Complexity (High, Medium, Low)
- Skills (comma-separated skill names, or `none`)
- Status (PENDING, IN PROGRESS, DONE)
- Agent owner (when claimed)
- Start time (when claimed)
- Completion time (when done)

Complexity expresses relative difficulty. It does not permanently bind a task to a specific model or agent.

## prompt.md template

```markdown
# [Project Name] — Project Context & Task Tracker

## Project Summary & Specifications
* **Business Goal:** [What the project is, who it is for, and its primary objective]
* **Core Features:** [3-5 major features]
* **Tech Stack:**
  * Frontend: [e.g., React 19 + TypeScript, Next.js, Tailwind CSS]
  * Backend: [e.g., Node.js, Express, Python FastAPI, Laravel]
  * Database: [e.g., PostgreSQL, MongoDB, Firebase]

---

## System Instructions for AI Agent

> **Multi-Agent Compatible (Synchronized):** Multiple agents can run this file in parallel. **Never edit `prompt.md` directly without locking** — always use `scripts/adams-lock.sh` so only one agent modifies the tracker at a time. Each agent atomically claims one available task, executes it, and marks it done before picking another. Never touch a task that is already `IN PROGRESS` or `DONE`. **Planning without executing is not allowed** — you must edit actual files to complete a task.

### Workflow
1. **Context Initialization:** Read all project `.md` files and review relevant specifications.
2. **Atomic Task Selection & Claim:** Claim the next `PENDING` task via the lock script:
   ```bash
   ./scripts/adams-lock.sh claim --agent <your-agent-id> [--priority High,Medium,Low]
   ```
   (If you need to make a custom edit to `prompt.md`, run `KEY=$(./scripts/adams-lock.sh acquire --agent <your-agent-id>)`, use `read --key "$KEY"` / `write --key "$KEY"`, and finish with `release --key "$KEY"`.)
3. **Skill Loading:** If the task lists Skills, read each referenced SKILL.md and follow its guidance.
4. **Execution:** Build/refactor the component following the task's instructions. **Edit actual files.**
5. **Verification:** Run the verification command specified in the task.
6. **Atomic Completion:** Mark the task `DONE` via the lock script and output a short summary report:
   ```bash
   ./scripts/adams-lock.sh complete --task <TSK-XX> --agent <your-agent-id>
   ```

---

## Prompts Stock

### Prompt for [TSK-XX]: [Task Title]
**Context:** [Why this task is needed and how it fits into the user journey]
**Skills:** [comma-separated skill names, e.g., `frontend-design`, `vit`, or `none`]
**Task:**
1. [Step 1: Specific instruction on what to build or fix]
2. [Step 2: Specific constraints, design requirements, or edge cases]
3. [Step 3: Required testing, responsiveness, or integration details]

---

## Status Table

| Task ID | Component / Task Description | Complexity | Skills | Status | Agent | Start Time | Completion Time |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| **TSK-01** | [Task Description] | High | [skills] | PENDING | - | - | - |
| **TSK-02** | [Task Description] | Medium | [skills] | PENDING | - | - | - |
| **TSK-03** | [Task Description] | Low | [skills] | PENDING | - | - | - |
```
