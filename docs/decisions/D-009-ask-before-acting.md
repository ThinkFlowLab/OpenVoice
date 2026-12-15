# D-009: A tool that changes anything runs only after the user says yes

**Status:** Accepted, 2026-12-07

## Context

Agent answers questions and can call MCP tools: reminders, notes, shortcuts on the Mac. A recognizer can mishear, and a
language model can misread a request, so a spoken sentence is weak grounds for an action the user didn't intend.
Speaker labels can be wrong in the same way.

## Decision

An MCP tool that changes anything runs only after the user confirms it: the host sends a `confirm` event, and the user
answers with a tap or a spoken yes or no. No answer within 60 s counts as no, and any negation wins. Read-only tools
(MCP `readOnlyHint`) run without asking; a server can require confirmation for all its tools. A request that can't
ask, such as a plain `POST /v1/respond`, has its actions declined. Speaker labels are advisory and never authorize an
action.

## Consequences

- Every action has a visible question in the Agent window, and nothing runs while it waits.
- Tool servers should mark read-only tools, or users are asked about lookups too.
- The evals check that plain requests decline actions (`host/eval`, tool choice).

## Source

b9bea88 (host: confirm before acting) and 9397ccc (MCP tools in respond mode); the rule in
[AGENTS.md](../../AGENTS.md); [MCP Tools](../subsystems/mcp-tools.md).
