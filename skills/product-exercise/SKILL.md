---
name: product-exercise
description: Run the product exercise's exploratory "break it" layer (layer e) — the twelve charters C1–C12 in the app's apps/console/docs/qa/exercise/charters/ — through Chrome, the alethia CLI and an MCP client, write each finding as one ledger line, and file it with scripts/exercise/file-findings.mjs (sev:1/sev:2 at once, sev:3/sev:4 in the weekly digest, security only to this private repo). Use when the maintainer says "run the exercise", "run the break-it charters", "run charter C5", or "run the static half of the exercise". Its full mode signs up a fresh production account, so it is never model-invoked.
argument-hint: "static | charter <C1..C12> | full | file <ledger>"
disable-model-invocation: true
license: AGPL-3.0-only
---

# The exploratory "break it" run (layer e)

The signed-off design is the management repo's
`spec/features/beta-2027-01-31/product-exercise.md`: §4.5 covers this layer and §11 holds the
rulings D1 (where it runs), D3 (severity) and D5 (spend). The charters are public and live in the
app at `apps/console/docs/qa/exercise/charters/`. Each one states its goal, steps, oracle and severity
guide, and **the charter file is the procedure for that charter**. This skill holds the rest: how a
run is set up and bounded, how a finding is written, and where it goes. That part is private because
it names the test mailbox, the box and the private ledger.

Every path below is relative to the **app checkout** unless it starts with `../harness/`.

---

## 0 · Modes

| Mode | Runs | Needs | Spend |
|---|---|---|---|
| `static` | the static half of C12 (steps 1–5), plus C7 step 5 from a tool list the client already holds | the repository and CI artifacts only | none |
| `charter <Cn>` | one charter, in the place D1 assigns it | that charter's preconditions | box charters: one bring-up (EUR 1 under the guard) |
| `full` | C1–C12. This is the only mode that counts toward predicate X6 | everything in §1 | one box bring-up for C2, C4 and C11 together |
| `file <ledger>` | files an existing ledger (§4) | `gh` auth | none |

`static` is the mode an agent may run without the maintainer present. Every other mode creates
production rows, so the maintainer names it.

---

## 1 · Preconditions, in order. Each one is a hard refusal

A refusal means: say which precondition failed and what would fix it, then **stop**. Never work
around one.

1. **The tree under test.** Run `git -C <app> rev-parse HEAD` and record it. For a prod charter,
   also record the deployed build (`window.__ENV.NEXT_PUBLIC_APP_VERSION`). A finding against a
   build nobody can name cannot be reproduced.
2. **The inventory reads clean.** Run `pnpm check:exercise-inventory`. If it is stale, every `ref`
   you write may be refused by the filer. Regenerate the inventory on a branch, or run against
   `dev`'s copy, before measuring.
3. **The filer works.** Run `node scripts/exercise/file-findings.mjs --self-test`.
4. **`gh auth status`.** The run files issues at the end. Finding out the token is missing after
   two hours loses the run.
5. **Browser charters (C1, C3–C11):** load the Chrome tools in **one** `ToolSearch` call (see the
   `claude-in-chrome` skill). Telemetry must be off, checked the same way as
   `../harness/skills/console-prod-qa/SKILL.md` §0 step 6. A run that sends synthetic funnels to
   PostHog corrupts the numbers the business reads.
6. **Prod charters (D1):**
   - The plus-addressed test mailbox exists, and you can read its codes. The maintainer creates it
     (spec §12, due Dec 20). If it is missing, C1, C3 and C7 are `NOT RUN: no test mailbox`.
   - The account address is `<mailbox>+px-<run_id>@<domain>`. One fresh account per run, never an
     account that already exists.
   - The org is created with the `test_organization` flag. Confirm the flag on the org before the
     first write. **An org without the flag is a refusal**: it would count toward analytics and
     billing.
7. **Box charters (C2, C4, C11):** run `pnpm env:status` and take a slot only if one is free.
   Release it with `pnpm env:down`, and reap the box when the run ends (`pnpm env:reap --now`).
   Read `../harness/skills/box/SKILL.md` first. Never run C2, C4 or C11 against production.
8. **Mint the run id:** `px-<yyyy-mm-dd>-<label>`, UTC (`px-2026-12-16-static`). Name every resource
   the run creates `px-<run_id>-…`.

---

## 2 · The blast radius

**Allowed:** writes in the run's own fresh test org (prod), or in the box environment. Plans, design
edits, project creation, invitations to the run's own plus-addressed accounts, and staff usage
presets on the run's org.

**Forbidden, without exception:**

- **Apply, deploy, destroy or release on any cloud.** No charter needs one. Plans are free and an
  apply is not (D5 allows no exploratory cloud spend). Stop at `request_apply`'s approve link and
  never open it.
- **Any org other than the run's own**, including the maintainer's QA org that `console-prod-qa`
  uses.
- **C2, C4 and C11 on production.** These three are destructive by design.
- **Any email to an address other than the run's `+px-` aliases.**
- **Any real repository** in C10 other than the scratch repository in the test GitHub organization.
- **`set -x`, `bash -x`, or printing any credential.** Tokens for the CLI and MCP go through
  `pnpm creds`, and only the redacted output appears in evidence.

---

## 3 · Running a charter

Open the charter file and follow its steps in order. For each step:

1. Do the step on every surface the charter names.
2. Compare the result with the charter's **oracle**. When the oracle says broken, write a finding
   (§4) at once, before moving on. A finding written from memory at the end loses its evidence.
3. Record the timings you saw against `apps/console/perf-budgets.yaml` by id, even when they are
   within budget. A measured value, never an estimate, is what lets a row leave `PROPOSED`. Do not
   record it into the YAML from an exploratory run: `perf-budgets.mjs --record` is for the layer
   that owns the row. Put the value in the run record.
4. When a step cannot run, write `NOT RUN: <reason>` in the run record. A skipped step is never
   written down as a pass.

**One defect, one finding.** The same broken control on ten routes is one finding with one `ref`
and nine `also_refs`, because the fingerprint covers the surface kind and the symptom, not the
route. Before writing a new finding, search the run's ledger for the same symptom.

**Dedupe against the board before you start**, not only when filing. Read
`gh issue list --label qa:exercise --state all --json number,title,body --limit 1000` (never
`--search`) and skip symptoms already filed. A known defect is re-recorded only when it got
worse.

---

## 4 · Writing and filing findings

### 4.1 One line per finding

The schema is `docs/exercise/findings.schema.json` (`product-exercise-finding/v1`). The required
fields are `schema id run_id charter surface ref title severity repro evidence fingerprint status
security`. The notes that matter:

- `ref` must be an entry of `docs/exercise/inventory.json` for its `surface`: a console route, a
  CLI command path, an MCP tool name, a GitHub flow id, a state-machine enum, or a shape
  `cloud/source/placement/management`. A docs page or an e-mail is not a surface. Use the
  command or tool the page gets wrong, and put the page in `evidence`.
- `title` is the symptom in one sentence. It is what the fingerprint covers, so leave out ids, run
  names and anything else specific to this run.
- `fingerprint`: run `node scripts/exercise/file-findings.mjs --fingerprint <surface> "<title>"`.
  Never compute it by hand. The filer recomputes it and refuses a mismatch.
- `repro` lists steps a person or a test can follow. `evidence` holds screenshots, request ids,
  CLI `-o json` output and artifact URLs. **Never a secret**, and never another customer's data.
- `severity`: the charter's guide, applied with the README's three rules. When unsure, take the
  higher and say why. "Wrong state shown" is `sev:2`. Security findings are handled separately
  (below).
- `status: open` until filed.

### 4.2 Two ledgers. Security findings never enter the public one

| Finding | Ledger | Filed to |
|---|---|---|
| `security: false` | `apps/console/docs/qa/exercise/runs/<date>-<label>.findings.jsonl` (public, committed with the run record) | the app repo: sev:1/sev:2 as their own issues, sev:3/sev:4 in `[px] digest <YYYY-Www>` |
| `security: true` | `../harness/skills/product-exercise/ledger/<run_id>.jsonl` (this private repo) | a private issue in `alethialabs-io/harness` |

A finding is **security class** when describing it would tell an attacker something. That covers a
cross-org read, an authorization bypass, a secret in a response or a log, markup or a shell
metacharacter that executes, a token that outlives its revocation, or webhook spoofing. The public
run record says only `1 private finding` and names no route, tool or symptom. The app repository is
public, and a description in a PR, an issue, a commit message or a CI log is a disclosure. The filer
enforces part of this: it refuses a ledger inside the app checkout that holds a `security: true`
line, and it files security lines only to a repository that reads `PRIVATE`. The other part is
yours: **do not write the symptom anywhere public, not even in the run record's prose.**

### 4.3 Filing (ruling D3)

From the app checkout:

```bash
node scripts/exercise/file-findings.mjs --validate <ledger>     # schema, fingerprints, refs
pnpm exercise:file-findings <ledger>                            # dry run: what would be filed
pnpm exercise:file-findings <ledger> --file                     # file it

# the private ledger: security lines only, to this repo
pnpm exercise:file-findings ../harness/skills/product-exercise/ledger/<run_id>.jsonl --file --private-repo alethialabs-io/harness
```

- `sev:1` and `sev:2` are filed **at once**: run `--file` as soon as one is written, not at the end
  of the run. An open `sev:1` blocks a promotion (D2), so tell the maintainer in the session, by
  issue number, when you file one.
- `sev:3` and `sev:4` go into the week's digest. The filer extends it in place, so filing several
  times in one week is fine.
- Never pipe the filer. A pipe reports the exit code of its last command.
- After filing, set each line's `status` to `filed` and `issue` to `owner/repo#n`, and run
  `--validate` again.

An **instrument finding** is a defect in the exercise itself: the inventory, the filer, or a
charter's oracle. It has no product `ref`, so it is not a ledger line. File it as a plain
`wave:beta-exercise` issue and name it in the run record.

---

## 5 · The run record

Write `apps/console/docs/qa/exercise/runs/<date>-<label>.md` and link it from the table at the end of
`apps/console/docs/qa/exercise/README.md`. Commit both with the public ledger in one non-draft PR into
`dev`. The record holds:

1. Date, the app tree (SHA) and the deployed build; the mode; whether the run counts toward X6
   (only `full` does).
2. One row per charter C1–C12: `RAN`, `PARTIAL: <steps>`, `STATIC HALF`, or `NOT RUN: <reason>`.
3. Per charter: what was checked and what it found, with every **clean** result scoped to what was
   enumerated. "Every `alethia` line in 248 docs pages resolves" is a result. "The docs are fine"
   is not.
4. The timings observed, by `perf-budgets.yaml` id.
5. The findings table: id, severity, ref, and the issue it became. Security findings appear only as
   a count.
6. What the next run needs that this one lacked.

---

## 6 · After the run

- Release the box slot and reap the box (`pnpm env:down`, `pnpm env:reap --now`).
- Leave the run's prod org in place. The ordinary deletion path removes test orgs after 7 days
  (D1), so do not delete it by hand.
- Run the next `full` run weekly and after each promotion. X6 needs the newest `full` run to be at
  most 7 days old and to have found no new `sev:1` or `sev:2`.
- Each finding, once fixed, becomes a deterministic test in layers (a)–(d), and the PR that adds
  that test closes the issue. The run does not close issues itself.
