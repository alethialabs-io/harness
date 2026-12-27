#!/usr/bin/env bash
# measure-pages.sh — the BOX half of measuring the five redesigned console pages (connectors, jobs,
# approvals, evidence, alerts) in ONE sitting, so the box is brought up once for all of them.
#
# WHAT CI ALREADY MEASURES, AND IS NOT REPEATED HERE. The release gate's `audit` and
# `audit-interaction` legs run on a CI-seeded org without the box: loading, skeleton and error
# (T6, B1–B5), permission-denied (T7), overflow, overlays, axe in both themes, console errors,
# time to interactive (R1–R7), lab LCP per route class (R9), every enabled control does something
# (R8), and the filter URL round trip (F8–F10). Dispatch them with
#   gh workflow run release-gate.yml --ref dev -f legs=audit,audit-interaction
# and record their verdicts in docs/beta/pages/ledger.json `measurements`.
#
# WHAT ONLY THE BOX CAN MEASURE, WHICH IS THIS SCRIPT.
#   1. Every modal and hidden detail on REAL-LOOKING data. The CI fixture is deliberately minimal
#      (one project, one job, one support case), so a receipt, an exception window, a delivery
#      history or a decided approval never renders there. The box env is seeded with the demo org
#      (apps/console/scripts/seed-demo.ts): jobs with verify reports and signed receipts, evidence,
#      approvals in every state, alert rules and deliveries, connectors.
#   2. Each page's EMPTY state in a brand-new organisation (T5 needs an org with no rows).
#
# It never resets a database: the empty org is a second sign-up in the same env, not --fresh.
#
# Usage (from the app's MAIN checkout, which is on dev — the env is named after the branch):
#   ../harness/scripts/box/measure-pages.sh            bring up, print the walk, write the results file
#   ../harness/scripts/box/measure-pages.sh --box      the same, restoring a reaped box first
#   ../harness/scripts/box/measure-pages.sh --down     release the env slot and reap the box
#
# The results file it writes is what the ledger PR is made from; nothing here edits the ledger.
set -euo pipefail

APP_DIR="${ALETHIA_APP_DIR:-$(pwd)}"
[ -f "$APP_DIR/docs/beta/pages/ledger.json" ] || {
  echo "run from the app checkout (docs/beta/pages/ledger.json not found in $APP_DIR)" >&2
  exit 64
}
cd "$APP_DIR"

if [ "${1:-}" = "--down" ]; then
  pnpm env:down
  pnpm env:reap --now
  exit 0
fi

branch="$(git rev-parse --abbrev-ref HEAD)"
sha="$(git rev-parse --short HEAD)"
[ "$branch" = "dev" ] || echo "⚠ measuring branch '$branch', not dev — the ledger records dev." >&2

echo "▸ Who holds the box (2 env slots; do not take the last one from someone else):"
pnpm env:status || true

if [ "${1:-}" = "--box" ]; then
  echo "▸ Restoring the box first (--box)."
  pnpm env:box
fi
echo "▸ Bringing up the env for '$branch' (seeded with the demo org). If it says the box is down, rerun with --box."
pnpm env:up

stamp="$(date -u +%Y-%m-%dT%H%MZ)"
out_dir="$HOME/.alethia/measure/$stamp"
mkdir -p "$out_dir"
results="$out_dir/results.md"

cat >"$results" <<EOF
# Box measurement — five redesigned pages — $stamp — $branch @ $sha

Sign in as dana@acme.example (owner of "Acme Cloud"); the OTP is in \`pnpm env:logs\`.
For the empty pass, sign up a NEW address in the same env and create an org with nothing in it.
Mark each line PASS / FAIL (+ one line saying what broke). A FAIL is a bug to file, not a pass with a note.

## Connectors — /<org>/~/connectors
- [ ] List shows every seeded connection with its state; nothing sits empty or decorative
- [ ] "Add a connection" picker: every provider tile opens its own flow; Esc and the close button leave no trace
- [ ] A cloud account: rename (dialog saves, list updates in place, no success toast for what the screen shows)
- [ ] Connected agents: the grants list; revoke opens a simple confirm naming what gets interrupted; the row leaves
- [ ] Disconnect: confirm names the consequences; cancel changes nothing
- [ ] Reload and a copied link restore the open item and filters
- [ ] EMPTY (new org): the empty state leads to a first action

## Jobs — /<org>/~/jobs
- [ ] "Needs attention" group on top holds only what needs a person (waiting approval, failure, stuck queue, drift)
- [ ] Selecting a job puts it in the URL; reload restores it
- [ ] Changes tab: before/after values, sensitive values never shown
- [ ] Log tab: phase markers, find in log (server-side), download
- [ ] Approval tab: the request, who can decide, a link to the full review
- [ ] Details tab: requested via, duration vs typical, related jobs / re-run lineage
- [ ] Cancel (running job): confirm, then the row's state changes in place
- [ ] Re-plan / re-run on a failed job: one primary action, new job appears linked
- [ ] EMPTY (new org): the empty state leads to a first action

## Approvals — /<org>/~/approvals and /<org>/~/approvals/<id>
- [ ] Inbox rail beside the open request; ?selected= survives reload; tabs page by keyset
- [ ] Waiting destroy (approval:destroy-dev): approve only from the full review; the inbox says so
- [ ] Full review: Conversation, Changes and Checks tabs each carry real content
- [ ] Approve a destroy: alert-dialog, then "sign in again" when the session is not fresh; the pane shows the outcome
- [ ] Deny with the one-line reason; the requester's view shows the reason
- [ ] Decided requests (used, denied, expired) show the four-step outcome
- [ ] Access change /approvals/changes/<id> (idle timeout): review and decide
- [ ] Your own request is handed to the second approver, not decidable by you
- [ ] Keyboard help dialog opens and closes
- [ ] EMPTY (new org): the empty state

## Evidence — /<org>/~/evidence
- [ ] Environment list; selecting one shows the chain of custody
- [ ] Receipt: signature verdict decided on the server; a mismatched signature outranks drift
- [ ] Checks carry plain-language names
- [ ] Exception window: create with a custom length, renew, expire; each dialog validates and explains
- [ ] Export bundle downloads and names what it contains
- [ ] History reads back in order
- [ ] EMPTY (new org): the empty state

## Alerts — /<org>/~/alerts
- [ ] Rules list: only events that fire are offered; "open now" catch-up on enabling a rule
- [ ] Destinations: email (members only), webhook (secret shown once), PagerDuty, Microsoft Teams (Workflows URL; a retired connector URL is refused), Google Chat, Mattermost
- [ ] Send a test to each destination; the activity row records it
- [ ] Activity: status, destination, attempts, last error; retry a failed delivery
- [ ] Acknowledge / snooze / resolve an alert; the bell agrees
- [ ] EMPTY (new org): the empty state

## Performance on the seeded org (Chrome DevTools, 4x CPU, both themes) — one line per page
- connectors:
- jobs:
- approvals:
- evidence:
- alerts:
EOF

url="$(pnpm -s env:status 2>/dev/null | grep -Eo 'https://[^ ]+' | head -1 || true)"
echo
echo "▸ Env up${url:+ at $url}. Walk the checklist, filling in:"
echo "    $results"
echo "▸ When done: ../harness/scripts/box/measure-pages.sh --down   (releases the slot, reaps the box)"
