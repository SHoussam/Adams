# ADAMS

## Autonomous Diagnostic and Agentic Management System

ADAMS is a reusable workflow for AI coding agents.

Its purpose is to automate the coordination work that a developer would normally do by hand: understand the project, diagnose what needs to happen, break the work into focused tasks, and hand those tasks to agents through a shared plan.

ADAMS turns that process into a repeatable skill that an AI agent can follow.

## What ADAMS Is For

When working on a software project with AI, it is common to do the same preparation work again and again:

- explain the project and the objective
- decide what needs to be done
- split the work into manageable tasks
- choose which agents should work on difficult or simple tasks
- write clear, focused task instructions
- keep the plan visible to every agent
- update the plan when the project changes

ADAMS exists to make that workflow repeatable.

Instead of manually explaining the process every time, an agent can use the ADAMS skill and follow the same working method from project to project.

## The Core Idea

ADAMS separates the work into two responsibilities, backed by two complementary skills:

**Manager (`adams` — [`SKILL.md`](SKILL.md))** — understands the overall objective, reads the project's current state, diagnoses what needs to happen, and writes the execution plan (`prompt.md`).

**Workers (`adams-work` — [`skills/adams-work/SKILL.md`](skills/adams-work/SKILL.md))** — read `prompt.md`, claim tasks atomically via `scripts/adams-lock.sh`, implement and verify them, and mark them complete without overwriting other parallel agents.

The skill's own cycle is:

```text
Understand
    ↓
Diagnose
    ↓
Plan
    ↓
Create prompt.md
    ↓
Stop
```

The Manager's job ends when `prompt.md` is ready. Workers pick up the plan from there.

## The Shared Project File

ADAMS uses a single shared file called `prompt.md` for the current work cycle.

The file contains the project context, instructions, task descriptions, task complexity, and task status.

Workers read the same file and claim available tasks from it.

A task normally moves through:

```text
PENDING → IN PROGRESS → DONE
```

A worker must claim a task before working on it and must not deliberately work on a task that another worker has already marked `IN PROGRESS` or `DONE`.

The file therefore gives the agents a common view of the work instead of requiring a separate file for every task.

## Synchronized Multi-Agent Access (`scripts/adams-lock.sh`)

When multiple AI agents work in parallel on the same `prompt.md`, direct concurrent edits can cause race conditions — two agents claiming the same task, or one agent overwriting another agent's status update.

ADAMS prevents this with [`scripts/adams-lock.sh`](scripts/adams-lock.sh), a zero-dependency Bash synchronization script (Linux/macOS) that works like Java's `synchronized` block with a key lease:

- **Atomic locking:** Uses POSIX-atomic `mkdir` lock directories and atomic temp-file + `mv` writes.
- **Exclusive key lease:** `acquire` blocks until the lock is free and returns a unique key. Only the agent holding that key can `read`, `write`, `renew`, or `release` the file.
- **Stale-lock recovery:** Locks carry a TTL (default 120s) so a crashed agent never deadlocks other workers.
- **Atomic task commands:** `claim`, `complete`, and `list` handle locking and unlocking automatically.

### Quick Usage

```bash
# Atomic task workflow (Workers)
./scripts/adams-lock.sh claim --agent worker-1 --priority High,Medium,Low
./scripts/adams-lock.sh complete --task TSK-01 --agent worker-1
./scripts/adams-lock.sh list --status PENDING

# Key-based critical section (Manager or custom edits)
KEY=$(./scripts/adams-lock.sh acquire --agent manager)
./scripts/adams-lock.sh read --key "$KEY" > /tmp/prompt.md
# ... edit /tmp/prompt.md ...
./scripts/adams-lock.sh write --key "$KEY" --input /tmp/prompt.md
./scripts/adams-lock.sh release --key "$KEY"
```

Run the concurrency test suite with:

```bash
./scripts/test-adams-lock.sh
```

## Complexity-Based Work

Every task has one of three complexity levels:

- **High**
- **Medium**
- **Low**

Complexity describes the difficulty of a task. It does not permanently assign a task to a particular model.

Different workers can use different priority orders. For example:

```text
Strong worker:
High → Medium → Low

Standard worker:
Medium → Low → High

Light worker:
Low → Medium → High
```

This makes it possible to use stronger agents where they provide the most value while allowing lighter agents to handle simpler work.

## Working With Different AI Agents

ADAMS is intended to be independent from any single AI coding tool.

Today, a project may use agents such as OpenCode or Google Antigravity. Later, the same ADAMS workflow can be used with another coding agent without changing the underlying method.

The workflow should describe **what the agents need to do**, not depend on one specific vendor or application.

## First-Time Setup

When ADAMS is used in a new environment, the agent should help the user configure the available workers for that environment.

The setup should identify things such as:

- which coding agents are available
- which agent or model should be preferred for High-complexity work
- which should be preferred for Medium-complexity work
- which should be preferred for Low-complexity work

That configuration should be stored separately from the core ADAMS workflow so the skill itself remains reusable.

The workflow can then be reused without asking the user to repeat the same configuration every time.

## How a Typical ADAMS Run Works

A normal run looks like this:

```text
User provides objective
        ↓
ADAMS Manager (adams) understands the project
        ↓
Manager diagnoses what needs to happen
        ↓
Manager creates or updates prompt.md
        ↓
Workers (adams-work) are started in parallel
        ↓
Workers claim available tasks atomically via scripts/adams-lock.sh
        ↓
Workers implement, verify, and mark tasks DONE atomically
```

The Manager skill (`adams`) completes its cycle once `prompt.md` is ready. Worker execution continues from that file using the `adams-work` skill.

## Why ADAMS Matters

ADAMS is designed to make AI-assisted development more consistent and easier to repeat.

Instead of treating every AI session as a separate conversation, it provides a shared way of working:

**diagnose → organize → execute**

The value of ADAMS is not a particular model or coding tool. The value is the workflow itself.

## Repository Structure & Skills

```text
Adams/
├── SKILL.md                      # Manager skill (`adams`) — diagnose, plan, create prompt.md
├── skills/
│   └── adams-work/
│       └── SKILL.md              # Worker skill (`adams-work`) — claim, execute, verify, complete
├── scripts/
│   ├── adams-lock.sh             # Synchronized lock & atomic task manager for prompt.md
│   └── test-adams-lock.sh        # Concurrency and functional test suite
└── README.md
```

- **`adams` ([`SKILL.md`](SKILL.md))** — teaches the Manager agent how to ground the plan in the project's current state, discover available skills, diagnose work, and write `prompt.md`.
- **`adams-work` ([`skills/adams-work/SKILL.md`](skills/adams-work/SKILL.md))** — teaches Worker agents and subagents how to claim tasks atomically via `scripts/adams-lock.sh`, load referenced skills, implement and verify changes, handle blockers, and mark tasks `DONE` without overwriting other agents.

Both skills are reusable across projects and compatible with different agent tools (OpenCode, Antigravity, Claude Code, Codex, etc.).

## Project Files Used by the Workflow

The workflow uses a single project-level state file:

```text
prompt.md
```

`prompt.md` describes the current work cycle: project context, worker instructions, task prompts, task complexity, task skills, and task status.

Workers read the same file and claim available tasks from it. The file makes the work visible and understandable to both the developer and the agents.

## The Long-Term Vision

ADAMS is intended to become a reusable skill that can be carried from one AI coding environment to another.

The goal is simple: configure the available agents once, give the Manager an objective, and let the ADAMS workflow organize the rest of the work in a consistent way.

The underlying method should remain stable even as the AI tools used to perform the work change.
