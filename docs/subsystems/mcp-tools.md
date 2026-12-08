# MCP Tools

Status: Listen milestone, on `main`. Code: `host/sessions/mcp_tools.py`, the tool loop in `respond` (`host/sessions/app.py`), and an example server, `host/mcp_servers/mac.py`. API and configuration: "MCP tools and confirmations" in [reference.md](../reference.md).

**Owns:** the host as an MCP client: starting the servers in `OPENVOICE_MCP`, offering their tools to the respond-mode model, and asking the user before any tool that changes something runs. **Depends on:** [voice-sessions](voice-sessions.md) for the `confirm` event and its answers.

## Safety rules (AGENTS.md)

- **A tool that changes anything asks first.** Only a tool that declares `readOnlyHint` runs straight away. A server's `confirm` can be `"auto"` or `"always"`; there is deliberately no `"never"`, and any other value falls back to `"auto"`.
- **Silence is no.** An unanswered `confirm` expires after 60 s and the action is declined, and so is every action in a request that cannot ask (a plain `POST /v1/respond` or `/v1/dictate` without a stream).
- **A spoken answer is bound to the action it answers.** In a listening session the utterance after a `confirm` is checked for yes or no (`prompts.yes_or_no`); anything else declines that action and is handled as a new request. A full utterance queue can delay a spoken answer past the timeout, which declines the action (safe); `POST /v1/confirm` still answers in time.
- **Speaker labels never authorise an action** ([speaker-labels](speaker-labels.md)).

## Behaviour worth knowing

- A server that fails to start is skipped with a warning; the host still runs.
- Tools keep their own names (a 4B model wrote prefixed names out as text instead of calling them); on a clash the later server's tool becomes `server__tool`.
- A tool's output is cut to 4,000 characters before it goes back to the model, and an action's result is framed so the model confirms what was done rather than repeating the request.
- Logs name the server, the tool and the error type only, never arguments or results.
- Unlike the built-in lookups, MCP tools are offered even with selected text: they run on this device, under the confirmation rules above.

Tool-choice checks against the example server: [host/eval](../../host/eval/README.md).
