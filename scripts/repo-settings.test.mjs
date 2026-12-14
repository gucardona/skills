import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { chmodSync, mkdtempSync, readFileSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { test } from "node:test";

const script = join(import.meta.dirname, "..", "plugins/gucardona/skills/app-standard/scripts/repo-settings.sh");

// A fake `gh`: logs every call (and the body sent on stdin) and answers from a table of "pattern<TAB>value" lines.
function run(args, answers) {
  const dir = mkdtempSync(join(tmpdir(), "repo-settings-"));
  writeFileSync(join(dir, "responses"), answers.map(([p, v]) => `${p}\t${v}`).join("\n") + "\n");
  writeFileSync(join(dir, "gh"), `#!/usr/bin/env bash
args="$*"
{ echo "$args"; [[ "$args" == *"--input -"* ]] && cat; } >> "$STUB_DIR/calls"
while IFS=$'\\t' read -r pat val; do
  if [[ "$args" == *"$pat"* ]]; then printf '%s\\n' "$val"; exit 0; fi
done < "$STUB_DIR/responses"
`);
  chmodSync(join(dir, "gh"), 0o755);
  const r = spawnSync("bash", [script, ...args], { encoding: "utf8", env: { ...process.env, PATH: `${dir}:${process.env.PATH}`, STUB_DIR: dir } });
  let calls = "";
  try { calls = readFileSync(join(dir, "calls"), "utf8"); } catch {}
  return { ...r, calls };
}

const SKILLS_CHECKS = "validate";
const good = [
  ["allow_auto_merge", "true"], ["allow_merge_commit", "true"], ["allow_squash_merge", "false"],
  ["allow_rebase_merge", "false"], ["delete_branch_on_merge", "true"], ["allow_update_branch", "true"],
  ["select(.name", "7"], [".enforcement", "active"], ["strict_required_status_checks_policy", "true"],
  ["allowed_merge_methods", "merge"], ["required_status_checks[]", SKILLS_CHECKS],
];

test("check passes on a repo that matches the standard", () => {
  const r = run(["check", "gucardona/skills:skills"], good);
  assert.equal(r.status, 0, r.stdout + r.stderr);
  assert.doesNotMatch(r.stdout, /FAIL/);
});

test("check names every drifted item and exits 1", () => {
  const drifted = good.map(([p, v]) => (p === "allow_squash_merge" ? [p, "true"] : p.startsWith("strict_") ? [p, "false"] : [p, v]));
  const r = run(["check", "gucardona/skills:skills"], drifted);
  assert.equal(r.status, 1);
  assert.match(r.stdout, /FAIL allow_squash_merge: expected false, got true/);
  assert.match(r.stdout, /FAIL ruleset strict: expected true, got false/);
});

test("check reports a missing ruleset", () => {
  const r = run(["check", "gucardona/skills:skills"], good.map(([p, v]) => (p === "select(.name" ? [p, ""] : [p, v])));
  assert.equal(r.status, 1);
  assert.match(r.stdout, /FAIL ruleset master: missing/);
});

test("apply patches the repo and creates the ruleset with the profile's checks pinned to GitHub Actions", () => {
  const r = run(["apply", "gucardona/gastos.app"], [["select(.name", ""]]);
  assert.equal(r.status, 0, r.stdout + r.stderr);
  assert.match(r.calls, /-X PATCH repos\/gucardona\/gastos\.app .*allow_auto_merge=true/);
  assert.match(r.calls, /-X POST repos\/gucardona\/gastos\.app\/rulesets --input -/);
  assert.match(r.calls, /"context":"analyze \(go, autobuild\)","integration_id":15368/);
  assert.match(r.calls, /"strict_required_status_checks_policy": true/);
  assert.doesNotMatch(r.calls, /__CHECKS__/);
});

test("apply updates the ruleset in place when it exists", () => {
  const r = run(["apply", "gucardona/skills:skills"], [["select(.name", "7"]]);
  assert.match(r.calls, /-X PUT repos\/gucardona\/skills\/rulesets\/7 --input -/);
  assert.match(r.calls, /"context":"validate","integration_id":15368/);
});
