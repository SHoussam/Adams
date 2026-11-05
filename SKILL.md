---
name: adams
description: Autonomous Diagnostic and Agentic Management System — a reusable workflow for coordinating AI coding agents through diagnosis, planning, and task creation. Use when organizing multi-agent work, breaking down projects into tasks, or creating structured execution plans.
---

# ADAMS

A workflow for organizing AI-assisted software work. The Manager understands the project, diagnoses what needs to happen, and produces a structured `prompt.md` with tasks. Workers then read that file and execute.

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

## Worker

The Worker implements. It reads `prompt.md`, claims tasks, and executes.

Responsibilities:
- Read `prompt.md`
- Find an available PENDING task
- Claim it: change status to IN PROGRESS, record agent and start time
- If the task lists Skills, read each referenced SKILL.md before implementation
- Follow the skill guidance during implementation
- Implement only the requested scope
- Verify the result when practical
- Mark DONE only when genuinely complete
- Report blockers, uncertainty, and partial completion honestly
- Look for additional available work after finishing

Rules:
- Never work on a task marked IN PROGRESS or DONE
- Never begin implementation before claiming the task
- Preserve existing behavior unless change is required
- Avoid unrelated refactoring
- Report uncertainty rather than guessing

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

> **Multi-Agent Compatible:** Multiple agents can run this file in parallel. Each agent picks one available task, claims it, executes, and finishes before picking another. Never touch a task that is already `IN PROGRESS` or `DONE`. **Planning without executing is not allowed** — you must edit actual files to complete a task.

### Workflow
1. **Context Initialization:** Read all project `.md` files and review relevant specifications.
2. **Task Selection:** Find the first task with the status `PENDING`.
3. **Atomic Start (Claim):** Change its status to `IN PROGRESS`, write your Agent identifier, and log the start time.
4. **Skill Loading:** If the task lists Skills, read each referenced SKILL.md and follow its guidance.
5. **Execution:** Build/refactor the component following the task's instructions. **Edit actual files.**
6. **Verification:** Run the verification command specified in the task.
7. **Completion:** Mark the status as `DONE`, log the completion time, and output a short summary report.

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
