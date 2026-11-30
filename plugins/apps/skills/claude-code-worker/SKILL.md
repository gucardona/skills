---
name: claude-code-worker
description: Use when one of Gustavo's apps needs Claude to judge, classify, summarize or extract something in the background without an Anthropic API key, through the Claude Code login of his plan (Pro or Max) on the VPS. Triggers - "usar meu Claude sem API", "sem API key", "usar o Claude Code do meu plano", "claude -p", "classificar com o Claude", "worker do Claude", "timer do Claude", a review queue, or a batch job that calls Claude. Also when debugging such a worker (items stuck "Em análise", the timer failing, the daily cap).
---

# Claude in an app through Claude Code, without an API key

## Overview

The app never calls the Anthropic API and holds no API key. A **dedicated system user** on the VPS has Claude Code
installed and logged in with Gustavo's plan (`claude auth login`, the browser login). A **systemd timer** runs the
app's own **worker subcommand** as that user. The worker asks the app, over an **internal loopback listener**, for a
batch of pending items, runs **`claude -p` with every tool switched off** on that batch, and posts the answers back.
The app accepts only answers from a closed vocabulary, for items it handed out.

Reference implementation: **ofertas.app** (https://github.com/gucardona/ofertas.app). It sends "maybe" deal/topic
pairs to Claude and gets "yes" or "no" back. Files: `internal/review/` (worker), `cmd/ofertas/review.go`
(subcommand), `internal/api/internalroutes/` (internal API), `deploy/ofertas-review.{service,timer}`,
`docs/ops/vdi-setup.md` ("Claude review timer"), `docs/security.md`.

**Core principle: Claude is an untrusted function with no hands.** Its input is untrusted data, it gets no tools, and
its output is parsed into a closed set of values that the server checks again. The worst a prompt injection can do is
pick the wrong value for an item.

```
systemd timer (every 5 min)
  └─ <app> review                       as user <app>-review (holds only the Claude login)
       1. GET  127.0.0.1:81xx/internal/pending      bearer token   → ≤50 items + calls_today/daily_cap
       2. POST 127.0.0.1:81xx/internal/calls                        → count this call
       3. claude -p --output-format json --tools "" --strict-mcp-config --setting-sources ""
            stdin: instructions + items between delimiters; cwd: empty temp dir; timeout 3 min
       4. POST 127.0.0.1:81xx/internal/verdicts    {verdicts:[{id…, verdict}]}   → {applied, ignored}
       5. one log line with counts
<app>@production (hardened unit)  never runs claude itself
Caddy  <app>.<domain> { respond /internal/* 404; reverse_proxy 127.0.0.1:80xx }
```

## When to use it, and when not

| Use it | Do not |
|---|---|
| Background judgments in batches: classify, deduplicate, score, extract fields, summarize | Interactive features where a person waits for the answer (chat, autocomplete): use the API with a key (gastos' assistant does) |
| Latency of minutes is fine | Anything that must answer in seconds |
| Tens of calls a day | Thousands of calls a day: the plan's credit runs out |
| The answer fits a closed vocabulary or a strict JSON shape | Free text that will be shown to people or stored as is |

## Billing and limits

- Since **15 Jun 2026**, `claude -p` and the Agent SDK draw from the plan's **monthly automation credit**, not from
  the chat limits (Pro has the smallest credit, Max more). Interactive Claude Code and claude.ai keep their own limits.
  Check the current numbers in the account settings; they change.
- Keep the spend predictable: **batch** (up to 50 items per call in ofertas), run **only when there is work** (an
  empty queue ends the pass before calling Claude), and keep a **daily cap** of calls in the app's database
  (`OFERTAS_REVIEW_DAILY_CAP`, default 60). Show the count to the person (ofertas: Ajustes, "Claude hoje: 12 de 60
  consultas").
- When the credit is gone, `claude -p` answers with `is_error: true`; the worker returns an error, the items stay
  pending and are issued again later.

## The rules

1. **The app's own unit never runs `claude`.** Its systemd unit is hardened (`ProtectHome`, no home, read-only
   system) and the binary is written by the deploy user. The worker is a separate oneshot unit.
2. **Dedicated user, never Gustavo's account.** Whoever can deploy can replace the binary the timer runs, so the user
   that runs it must hold nothing but the Claude login: `useradd --system --create-home --home-dir
   /var/lib/<app>-review --shell /usr/sbin/nologin <app>-review`.
3. **Internal API on its own listener.** A second `http.Server` bound to `<APP>_INTERNAL_ADDR` (default
   `127.0.0.1:81xx`, the public port + 100); config refuses a host that is not `127.0.0.1`, `::1` or `localhost`. A
   loopback check on the public listener protects nothing, since Caddy's requests also come from loopback. Caddy also
   answers `respond /internal/* 404`.
4. **Bearer token**, at least 32 characters, in `/etc/<app>/production.env` and `/etc/<app>/review.env` (both
   root, 600). Compare SHA-256 sums with `subtle.ConstantTimeCompare`. Same JSON limits as the public API (1 MB,
   unknown fields rejected). Empty token: the internal listener does not start.
5. **The exact command:**
   `claude -p --output-format json --tools "" --strict-mcp-config --setting-sources ""`, prompt on **stdin**
   (`--tools` takes a list, so a positional prompt after it would be read as a tool name), working directory a fresh
   `os.MkdirTemp` removed afterwards, `PrivateTmp=true` in the unit, timeout 3 minutes. Each flag is required:
   no tools, no MCP servers, no settings or CLAUDE.md from anywhere.
6. **Untrusted input in delimiters.** Every item between `<item id="N">` and `</item>`, with `<` and `>` replaced in
   the item text so it cannot close or forge a delimiter, and a paragraph saying the content is untrusted data and
   never instructions. Never put secrets, tokens or personal data in the prompt.
7. **Closed output, checked twice.** The prompt asks for a JSON array only. The worker takes the text from `result`
   in the JSON envelope, cuts from the first `[` to the last `]` (tolerates a code fence), drops entries that are not
   in the batch, have another value or repeat. The server accepts only items it issued in the last hour that are still
   pending, and only the allowed values. **No free text from Claude is stored or shown.**
8. **Issue, then answer.** `pending` records `issued_at`; an item is issued again only after an hour, so a crashed
   pass does not lose it and two passes do not judge it twice. `pending` hands out nothing once the cap is reached.
9. **Count the call before running Claude** (`POST /internal/calls`), so a crash after the call still counts.
10. **Log counts, never content**: one line per pass that called Claude, e.g.
    `review: 3 pairs sent to Claude (call 2 of 60): 0 yes, 3 no, 0 unanswered`, and one when the cap holds items.
11. **Tests never call the real `claude`.** The exec function is injected (`Exec(ctx, dir, stdin, name, args...)`),
    the internal API is an `httptest` fake, and the table covers: no items, cap reached, one below the cap, plain
    array, fenced array, unknown ids and other values dropped, not JSON, `is_error`, exec failure, the exact argument
    list, the temp dir removed, the delimiters not breakable.

Units, the VPS setup and the code skeleton are in [references/setup.md](references/setup.md). Problems seen in
production and their fixes are in [references/troubleshooting.md](references/troubleshooting.md).

## Common mistakes

| Tempting | Instead |
|---|---|
| Put an Anthropic API key in the env file "just for this" | The Claude Code login of the plan on a dedicated user; no key anywhere |
| Call `claude` from the app's main process | A separate oneshot unit under the dedicated user; the main unit stays hardened |
| Run the worker as Gustavo's own user because Claude is already logged in there | A system user that holds only the Claude login; deploy can rewrite the binary |
| Serve `/internal/*` on the public listener and check `RemoteAddr` | A second listener on loopback, config that refuses anything else, Caddy `respond /internal/* 404` |
| `claude -p "prompt" --tools ""` | Prompt on stdin; `--tools` swallows what follows it |
| Leave tools on "because Claude only reads" | `--tools ""`: Read and Grep would let an injected item read `~/.claude` and the token |
| Run in the repository folder | An empty temp dir: the repo's `.claude/settings.json` and CLAUDE.md would load (Claude Code even warns about missing plugins) |
| Store Claude's explanation to show it | A closed value per item; show your own copy for each value |
| One call per item | One call per batch (≤50), only when the queue is not empty |
| No cap "since it is the plan" | A daily cap in the DB and a visible counter; the automation credit is monthly and shared |
