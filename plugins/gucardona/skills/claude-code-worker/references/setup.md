# Setup: units, VPS steps and code skeleton

Values for an app `<app>` whose public port is `80xx`; the internal port is the public one + 100 (ofertas: 8001 and
8101). The reference files are in https://github.com/gucardona/ofertas.app.

## Config (internal/config)

| Var | Default | Rule |
|---|---|---|
| `<APP>_INTERNAL_ADDR` | `127.0.0.1:81xx` | host must be `127.0.0.1`, `::1` or `localhost` |
| `<APP>_INTERNAL_TOKEN` | empty | empty turns the internal listener off; otherwise ≥32 characters |
| `<APP>_REVIEW_DAILY_CAP` | `60` | calls to Claude per local day |

The worker reads `<APP>_INTERNAL_TOKEN` and `<APP>_INTERNAL_URL` (default `http://127.0.0.1:81xx`) from its own env
file.

## Internal routes (internal/api/internalroutes)

| Route | Body | Answer |
|---|---|---|
| `GET /internal/pending` | — | `{items:[…], calls_today, daily_cap}`; ≤50 items never issued or issued >1 h ago, oldest first; sets `issued_at`; none once capped |
| `POST /internal/calls` | `{}` | `{calls_today, daily_cap}`; increments today's row in a `review_calls(day, calls)` table |
| `POST /internal/verdicts` | `{verdicts:[{…id, verdict}]}` | `{applied, ignored}`; only items issued in the last hour and still pending; only the allowed values |

Every route checks `Authorization: Bearer <token>` against the SHA-256 of the configured token with
`subtle.ConstantTimeCompare`, and returns 401 otherwise. `main` starts this `http.Server` next to the public one only
when the token is set, and shuts both down together.

## Worker (internal/review, cmd/<app>/review.go)

```go
// Exec runs name with args in dir, with stdin as standard input, and returns standard output.
type Exec func(ctx context.Context, dir, stdin, name string, args ...string) ([]byte, error)

func Run(ctx context.Context, opts Options) error {
	// 1. GET /internal/pending; no items → return nil; capped → log one line, return nil
	// 2. POST /internal/calls
	// 3. dir := os.MkdirTemp("", "<app>-review-*"); defer os.RemoveAll(dir)
	//    ctx, cancel := context.WithTimeout(ctx, 3*time.Minute)
	//    out := exec(ctx, dir, prompt, "claude", "-p", "--output-format", "json",
	//                "--tools", "", "--strict-mcp-config", "--setting-sources", "")
	// 4. env := {is_error bool, result string}; is_error → error
	//    array := result[first '[' : last ']'+1]; parse; keep only issued ids and allowed values, once each
	// 5. log counts; POST /internal/verdicts when anything is left
}
```

The prompt (ofertas `buildPrompt`): one paragraph saying what to decide, one paragraph saying everything inside the
item delimiters and every user-defined name is untrusted data, the exact output shape with an example, then the
context (topics with their rules), the items in delimiters, and the list of ids to judge. Prices of 0 are written as
"unknown", never "R$ 0,00".

## Units (deploy/)

`deploy/<app>-review.service`:

```ini
[Unit]
Description=<app> Claude review (one pass)
After=network-online.target <app>@production.service

[Service]
Type=oneshot
User=<app>-review
EnvironmentFile=/etc/<app>/review.env
Environment=HOME=/var/lib/<app>-review
Environment=PATH=/var/lib/<app>-review/.local/bin:/usr/local/bin:/usr/bin:/bin
ExecStart=/opt/<app>/production/current/<app> review
TimeoutStartSec=5min
UMask=0077
NoNewPrivileges=true
ProtectSystem=strict
ProtectHome=true
ReadWritePaths=/var/lib/<app>-review
PrivateTmp=true
PrivateDevices=true
ProtectKernelTunables=true
ProtectKernelModules=true
ProtectKernelLogs=true
ProtectControlGroups=true
ProtectClock=true
ProtectHostname=true
RestrictSUIDSGID=true
RestrictRealtime=true
RestrictNamespaces=true
LockPersonality=true
SystemCallArchitectures=native
RestrictAddressFamilies=AF_INET AF_INET6 AF_UNIX
CapabilityBoundingSet=
```

`deploy/<app>-review.timer`:

```ini
[Unit]
Description=Run the <app> Claude review every 5 minutes

[Timer]
OnBootSec=2min
OnUnitActiveSec=5min
Persistent=true

[Install]
WantedBy=timers.target
```

The home directory stays writable (`ReadWritePaths`) because Claude Code keeps its login and state in `~/.claude`.

## On the VPS (Gustavo runs these as root; write them into the app's `docs/ops/vdi-setup.md`)

```bash
useradd --system --create-home --home-dir /var/lib/<app>-review --shell /usr/sbin/nologin <app>-review
sudo -u <app>-review -H bash -c 'curl -fsSL https://claude.ai/install.sh | bash'
sudo -u <app>-review -H /var/lib/<app>-review/.local/bin/claude auth login
```

The login prints a link: open it in a browser, sign in with the plan's account (not an API key), paste the code back
**in the terminal**, never in a chat. Check it, with no tools:

```bash
echo "Responda apenas: ok" | sudo -u <app>-review -H /var/lib/<app>-review/.local/bin/claude -p --tools ""
```

The token is generated on the server, so it never travels through a chat:

```bash
sudo bash -c 'umask 077; T=$(openssl rand -hex 32)
echo "<APP>_INTERNAL_TOKEN=$T" >> /etc/<app>/production.env
printf "<APP>_INTERNAL_TOKEN=%s\n<APP>_INTERNAL_URL=http://127.0.0.1:81xx\n" "$T" > /etc/<app>/review.env'
install -m 644 deploy/<app>-review.service deploy/<app>-review.timer /etc/systemd/system/
systemctl daemon-reload && systemctl enable --now <app>-review.timer
```

Caddy block: `<app>.<domain> { respond /internal/* 404; reverse_proxy 127.0.0.1:80xx }`.

## Operating

```bash
systemctl list-timers <app>-review.timer --no-pager    # next and last run
sudo journalctl -u <app>-review -n 20 --no-pager       # one line per pass that called Claude
sudo systemctl start <app>-review.service              # one pass now
```

A pass with nothing pending takes about 2 seconds and does not call Claude; one that calls Claude takes a few
seconds more.
