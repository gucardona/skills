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
| Tens of calls a day | Thousands of calls a day: they eat the plan's usage limits |
| An app Gustavo owns, used by Gustavo and by people Gustavo invites by hand | An app open to the public, or to people Gustavo did not invite: use an API key (see the terms below) |
| The answer fits a closed vocabulary or a strict JSON shape | Free text that will be shown to people or stored as is |

## Usage, billing and the terms

**What it costs.** A `claude -p` run signed in with a plan draws from the plan's **usage limits**, the same ones
Gustavo's chat and interactive Claude Code use. There is no separate credit for it: a separate monthly credit for
`claude -p` and the Agent SDK was announced for 15 Jun 2026 and paused that same day; the monthly API credits added
on 7 Oct 2026 cover Max, Ultra and Team, and only runs with an API key (Anthropic help center, article 15036540,
read on 30 Nov 2026). So every call competes with Gustavo's own use. Keep it small:

- **batch** (up to 50 items per call in ofertas), and run **only when there is work**: an empty queue ends the pass
  before calling Claude;
- a **daily cap** of calls in the app's database (`OFERTAS_REVIEW_DAILY_CAP`, default 60), shown to the person
  (ofertas, Ajustes: "Claude hoje: 12 de 60 consultas");
- when the plan's limit is reached, `claude -p` answers with `is_error: true`; the worker returns an error, the items
  stay pending and are issued again later.

**What the terms say** (read on 30 Nov 2026):

- Consumer Terms (effective 8 Oct 2025), section 3, item 7: users may not access the services "through automated or
  non-human means, whether through a bot, script, or otherwise", "except when you are accessing our Services via an
  Anthropic API Key or where we otherwise explicitly permit it".
- Claude Code legal page: OAuth (the plan login) "is designed to support ordinary use of Claude Code"; "developers
  building products or services … should use API key authentication"; routing requests "through Free, Pro, Max, or
  Ultra plan credentials on behalf of their users" is not permitted.

A timer that runs `claude -p` on the plan login is at best a gray area under these terms, and the risk falls on
Gustavo's own Claude account. Gustavo accepted it twice: **on 30 Nov 2026 for apps only Gustavo uses** (ofertas
first), and **on 1 Dec 2026 for the people Gustavo invites to ofertas**. The second case is the one the Claude Code
legal page above calls not permitted: those people's requests go through Gustavo's plan. It is a decision about
risk, not a permission. Hold these limits:

- only for an app Gustavo owns, where every person was invited by hand (ofertas: a code made on the server, single
  use); **never** for an open sign-up, which would route strangers' requests through the plan;
- low volume, with one daily cap shared by everybody (ofertas: 60 calls a day), and a limit on what one person can
  queue (ofertas: 30 topics each). A per-person share of the cap is not built: one person can still use it up;
- say so in the app's `docs/security.md` and `docs/decisions.md`, with the date.

**The compliant switch changes only the env file.** `claude -p` uses an API key when `ANTHROPIC_API_KEY` is set, under
the Commercial Terms and billed to the Anthropic Console account: put the key in `/etc/<app>/review.env` (root, 600),
add `--model haiku` (or the smallest current model) to the arguments if the task allows, and run
`sudo -u <app>-review -H claude auth logout`. Set a monthly spend limit in the Console. Use this path for any app that
is open to the public, or whenever Gustavo prefers no risk on his account. Nothing in the app changes: ofertas moves
to a key by editing its env file only.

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
| No cap "since it is the plan" | A daily cap in the DB and a visible counter; every call comes out of the same limits as Gustavo's chat |
| Use the plan login for an app with an open sign-up | An API key in the env file; the plan login covers Gustavo's own apps and the people Gustavo invites by hand (decision of 1 Dec 2026) |
