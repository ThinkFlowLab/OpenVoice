# D-009: A tool that changes anything runs only after the user says yes

**Status:** Accepted, 2026-12-07

## Context

Agent answers questions and can call MCP tools: reminders, notes, shortcuts on the Mac. A recognizer can mishear, and a
language model can misread a request, so a spoken sentence is weak grounds for an action the user didn't intend.
Speaker labels can be wrong in the same way.

## Decision

OpenVoice requires confirmation before a tool changes anything. In the default `auto` mode, the host decides whether
to ask based on the tool server's `readOnlyHint`. It prompts when the hint is missing or false.

When confirmation is required, the host sends a `confirm` event. The Agent window shows the request, and the user
can click or say yes or no. No answer within 60 seconds counts as no, and any negation wins. A plain
`POST /v1/respond` cannot ask, so the host declines calls that require confirmation. Speaker labels never authorize
an action.

## Consequences

- If a server incorrectly marks a state-changing tool as read-only, the host can run it without asking in `auto` mode.
- Set `"confirm": "always"` for a server whose annotations you do not trust. The host then asks before every call.
- The evals check that plain requests decline actions (`host/eval`, tool choice).

## Source

b9bea88 (host: confirm before acting) and 9397ccc (MCP tools in respond mode); the rule in
[AGENTS.md](../../AGENTS.md); [MCP Tools](../subsystems/mcp-tools.md).
