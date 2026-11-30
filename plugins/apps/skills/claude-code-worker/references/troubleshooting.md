# Troubleshooting

Problems met while putting ofertas.app's worker in production, on 2026-11-30, and what they meant.

| Symptom | Cause | Fix |
|---|---|---|
| `status=203/EXEC` in `journalctl -u <app>-review` | The timer ran before the first deploy, so `/opt/<app>/production/current/<app>` did not exist | Nothing: it stops after the first deploy. Start one pass by hand to check |
| `Error: You must be logged in` or `is_error` about authentication | The worker user never logged in, or the login expired | `sudo -u <app>-review -H …/claude auth login` and paste the code in the terminal |
| `Plugin "superpowers" is enabled in project settings but isn't installed` when testing by hand | The test ran inside a repository folder, so its `.claude/settings.json` was read | Harmless in a test; the worker runs from an empty temp dir with `--setting-sources ""`, where it does not happen |
| `journalctl -u <app>-review` shows nothing for your user | Your user cannot read system logs | `sudo journalctl …` |
| Items stay pending for longer than two timer periods | The timer is failing, the cap is reached, or the answers were refused | Read the journal: the log line says how many were sent, answered and unanswered; Ajustes shows the day's count |
| Items wait about an hour after a failed pass | They were issued; an item is issued again only after the hour | Expected. A failed pass never loses items |
| Items appear "under review" long after the item itself was seen | The item became pending when a rule changed (a topic was created or edited), not when it was first seen | Expected; show the time the item entered the queue if it confuses people |
| `is_error: true` with a usage message | The plan's usage limit is reached (the same limit chat and interactive Claude Code use) | Items wait and are issued again later; lower the cap if it happens often |
| Claude answers prose or a fenced block | Models sometimes ignore "only JSON" | The worker cuts from the first `[` to the last `]`; anything else unparseable is an error and the items are issued again later |
