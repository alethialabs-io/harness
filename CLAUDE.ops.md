# Alethia — the maintainer operating contract (private half)

This is the private half of the app's `CLAUDE.md` (design #7975, step R3). `install.sh` loads it
into every session in the app checkout through `CLAUDE.local.md` (`@../harness/CLAUDE.ops.md`).
The public `CLAUDE.md` still binds you; this adds what needs company access: the spend budget,
production, the sandbox box, promotions and the fleet's guards.

**DRAFT.** Until the public `CLAUDE.md` is split (design PR 6), the same rules also appear there.
Where the two disagree, the public file is the one CI checks today; report the conflict.

**Paths.** A session runs in the app checkout, so paths here are relative to it. Files of this
private repo are written `../harness/<path>`. `node ../harness/scripts/check-ops-contract.mjs`
checks every path and `pnpm` script this file names, in the harness CI.

---

## 1. Non-negotiables

- **Never push to `dev`, `staging` or `main`, and never open a feature PR into `staging` or
  `main`.** Feature work goes to `dev`. **Promotions are agents' work when green**: the
  `release/<sha>` → `main` PR that `.github/workflows/promote.yml` opens at a pinned green dev
  commit (the `staging` hop is retired) merges with
  `gh pr merge <n> --merge --match-head-commit <head sha>`, which
  `../harness/hooks/guard-merge.sh` admits only when every check and every release-gate leg passed
  for exactly that head.
- **Infrastructure, production and paid services are yours when instructed — done properly.**
  `tofu apply`, prod dispatches, cloud writes, Stripe, Vercel and Cloudflare are not refused
  (maintainer, 2026-11-22). Do them the way an SRE would: `tofu plan -out=tfplan`, read and
  summarise the plan, then `tofu apply tfplan` — never a bare `apply` against a plan nobody read.
  Do not start such an operation on your own initiative; do it fully when told to.
- **Raw tokens go through the credential broker**: `pnpm creds <profile> -- <command>`
  (`pnpm creds --list`; the profiles are `../harness/scripts/creds/profiles.json`, names only). It
  puts values in the child's environment only and redacts its output. A missing value is stored by
  the maintainer with `! pnpm creds --set <profile>`.
- **Never run the app on this Mac.** See §2.
- **Escape hatches are the maintainer's, not yours**: `--no-verify`,
  `ALETHIA_ALLOW_MAIN_COMMIT`, `ALETHIA_ALLOW_FOREIGN_WT`, `ALETHIA_LOCAL_DEV`.

**What still stops you: the spend budget — and a deletion that cannot be backed up.** Everything
else is delegated.

*Spend* is metered by `../harness/hooks/guard-spend.sh` against **EUR 80 per rolling 7 days**,
shared by every instance, in the ledger `~/.alethia/spend-ledger.jsonl` (`pnpm spend:status` prints
the window). Each priced action (a box bring-up, an e2e dispatch or rerun, a disposable hcloud
create) is charged before it runs — even if it then never runs — and a ledger that cannot be read
or written refuses the charge rather than skipping it. One that would cross the budget is refused —
that is the only spend refusal, together with its **Hetzner sub-budget of EUR 40 per rolling 7
days** (maintainer ruling 2026-12-31; it was EUR 18): box bring-ups, disposable hcloud creates,
selfhost-nightly, hetzner e2e-nightly legs and reruns; at EUR 2.12 list price eighteen Hetzner full
bars fit a week. **AWS and Azure have no weekly budget**
(founder ruling 2026-12-20: over USD 1k of credits each): their e2e-nightly legs, one-click and
stack-proof runs, reruns and aws/az creates are recorded at EUR 0 (C-CREDIT), and a mixed run is
priced on its paid clouds only. GCP and Alibaba keep their prices until credits arrive. Production
dispatches are free; a workflow it cannot price is charged a conservative EUR 1; the gcloud/aliyun
expensive creates (clusters, instances, managed DBs) EUR 5 each; other cloud writes are free. hcloud without an explicit disposable `--context` stays refused,
because the default context on this Mac is another company's production. The budget is a constant
in the hook, so raising it is a reviewed PR to this repo.

*Deletion* is `../harness/hooks/guard-destroy.sh`, and it **backs up first, then allows**. Pushes
that overwrite or delete a remote ref fetch the remote's copy into `refs/safety/remote/<ts>/…`;
`gh repo delete|archive` mirrors the repo and exports issues and PRs; `gh release delete` downloads
it; protected `gh api` writes GET the resource first; tfstate deletion and `tofu state rm|mv|push`
copy or `state pull` the state; a non-local `db:reset`/`db:migrate` is `pg_dump`ed; alethia docker
volumes are tarred; an hcloud server delete snapshots it, an EBS volume delete snapshots it, a
`kubectl delete` exports the objects. Those backups land in `~/.alethia/backups/<kind>/<UTC ts>/`
with a MANIFEST saying how to restore — `pnpm backups:ls` lists them. **A backup that fails refuses
the command.** Still refused, because nothing can be backed up: a GitHub secret no `pnpm creds`
profile holds, RDS `--skip-final-snapshot`, Secrets Manager `--force-delete-without-recovery`, an
hcloud volume, a target the guard cannot read, publishing a snapshot; and, as self-sabotage,
credential directories and the repo's `.git`. Local git destruction (`reset --hard`, `clean`,
`checkout`/`restore`, `stash drop`, `worktree remove --force`, an `rm` in a work tree) is
**snapshotted first, then allowed**, under `refs/safety/<worktree>/<UTC timestamp>` — restore steps
are in `../harness/skills/box/SKILL.md`. A snapshot is restored as files, never checked out as a
branch. `.githooks/pre-push` refuses any pushed commit written by the snapshot identity. Neither
hook has an escape hatch. A hook that CRASHES allows; every refusal is an explicit exit.

## 2. Running the app — the Mac is not a runtime

Everything that *runs* the product runs on the sandbox box, one environment per branch:

```
pnpm env:up      # this branch gets a database, storage, an OpenFGA store, a URL
pnpm env:push    # after editing — rsync the working tree  (--watch to automate)
pnpm env:logs    # tail the console  ← sign-in codes are printed here
pnpm env:status  # every env, who holds it, capacity
pnpm env:down    # RELEASE the slot when you're finished with the branch
```

The box and its drivers live in this repo (#8567): `../harness/scripts/env.sh`,
`../harness/scripts/box/` and the stack `../harness/infra/sandbox/`. `pnpm env:*` reaches them through
the public shim `scripts/harness.sh` with your working directory unchanged, so the commands above are
still run from the checkout or worktree whose branch you mean.

The box is **shared** with every other instance and the maintainer: 2 environments (a measured
memory ceiling — an env needs 5–7 GB). Take a slot only when you need a *running* app — build,
type-check, lint and unit tests do not need one — and release it when you are done. **Ask
`pnpm env:status` what is there; do not assume a free slot.** There is no standing integration env.
If the box is down, restore it with `pnpm env:box` **from the main checkout** and reap it when you
finish. Raw `tofu apply` on the box stays refused; only these two wrappers are open.

The box bills by the hour it **exists**, running or idle — deleting it is the only thing that stops
the meter, so a box left up costs €69.49/mo against €0.72 reaped. Run `pnpm env:reap --now` when
you finish; `pnpm env:timer` makes that automatic after 90 idle minutes.

The local dev servers and the destructive resets are **blocked** by
`../harness/hooks/guard-runtime.sh`, and a raw compose bring-up by
`../harness/hooks/guard-compose.sh`. Measured reason: the laptop sat at 92% disk and 86% swap with
`go build` failing on ENOSPC, and the containers were never the cost — `next dev` was. Read
**`../harness/skills/box/SKILL.md`** before running anything.

## 3. Worktrees, enforced

`../harness/hooks/guard-worktree.sh` enforces two rules the public contract only recommends:
**never commit or rebase in the main checkout** (it is pinned to `dev` and shared by every session),
and **never write in a worktree another live instance holds** (`pnpm wt:who`). The lease library
(`scripts/lib/wt-lease.sh`) stays public.

## 4. Promotions and release PRs

**Mergify merges every dev PR; you never do** (maintainer ruling 2026-11-23, enforced by
`../harness/hooks/guard-merge.sh`). Do not run `gh pr merge` on a dev PR and do not comment
`@Mergifyio queue`.

**A promotion merge** (`release/<sha> → main`, opened by `.github/workflows/promote.yml` at one
green dev commit and never moved — the `dev → staging` and `staging → main` hops are retired and
refused) goes through the guard: `gh pr merge <n> --merge --match-head-commit <head sha>` (the
guard refuses without it and prints the exact command), never `--squash`, `--rebase`, `--auto` or
`--delete-branch`, one merge per command, and only once `gh pr checks <n>` shows nothing failed or
pending and every `Release gate (<leg>)` named in `.github/workflows/release-gate.yml` passed.

A release-please PR into `main` (head `release-please--branches--main--components--<c>`, author
`app/alethia-labs-ci`, changing only the files `release-please-config.json` says it writes) merges
the same way under the same checks, and only while `dev` holds no commit under that component that
`main` lacks (`docs/releases/README.md`, "A release can miss a commit"). Any other merge into
the public repo's `main` is the maintainer's, and `--admin` is never yours, in any repo. Never merge
a red PR.

**Every other `alethialabs-io` repo is different** (web, books, management, ops, hosted, harness, …):
there `main` is just the trunk, and agents merge green PRs into it (maintainer ruling 2026-12-01).
`guard-merge.sh` reads the PR's repository from the URL gh returns and admits
`gh pr merge <n> -R <owner/repo> --squash|--merge|--rebase --match-head-commit <head sha>` when every
check on exactly that head passed or was skipped, the PR is not a draft and not conflicting — never
with `--auto`.

## 5. The board

**Claiming board work:** don't hand-pick. Read **`../harness/COORDINATION.md`** and run
`../harness/scripts/claim-work.sh --class backend`, then `pnpm wt` the printed slug. Build only
within the issue's `scope:` globs and reference `Closes #<n>` in the PR. Decomposing a spec onto
the board is `../harness/skills/decompose/SKILL.md`; the autonomous loop is
`../harness/skills/foundry/SKILL.md`.

## 6. The private hooks

`install.sh` registers these in `.claude/settings.local.json` (`../harness/settings.fragment.json`).
Until the public deletion PR lands, the in-tree copies under `.claude/hooks/` are registered too,
so each guard runs twice. For a guard that only allows or refuses, that is harmless; for one that
**writes state** it is not. `guard-spend.sh` appends to the ledger, and with both copies registered
every priced action was charged twice (two `env:box` runs read EUR 4, not 2). It now records the hook
input's `tool_use_id` on each ledger line and appends nothing for a tool call already recorded, so
two copies charge once. A payload without that id is not deduplicated: the failure is a double
charge, never a missing one. A charge recorded twice before the fix stays in the ledger, which is
append-only; it ages out of the 7-day window. Any new guard that writes state must deduplicate the
same way.

| Hook | Event | What it does |
|---|---|---|
| `../harness/hooks/guard-worktree.sh` | PreToolUse · Bash + edits | Lease enforcement + no commits or rebases in the main checkout |
| `../harness/hooks/guard-runtime.sh` | PreToolUse · Bash | Blocks local dev servers and destructive resets |
| `../harness/hooks/guard-compose.sh` | PreToolUse · Bash | Blocks a raw `docker compose` bring-up |
| `../harness/hooks/guard-merge.sh` | PreToolUse · Bash | Public repo: `dev` is refused (Mergify merges it); a green promotion or release-please PR into `main` may merge with `--merge`; nothing else. Any other repo: a green, non-draft, non-conflicting PR may merge into any base with `--match-head-commit <head sha>`. `--admin` and an unresolvable repository are refused everywhere |
| `../harness/hooks/guard-spend.sh` | PreToolUse · Bash | Prices each spend action into the ledger; refuses one that crosses EUR 80 per rolling 7 days, or EUR 40 of Hetzner within it; AWS/Azure are free (credits) |
| `../harness/hooks/guard-destroy.sh` | PreToolUse · Bash | Backs up what a destructive command would destroy, then allows; refuses only what it cannot back up |
| `../harness/hooks/session-runtime.sh` | SessionStart | Runtime banner; warns when the harness you are running is stale |
| `../harness/hooks/session-cleanup.sh` | SessionStart · SessionEnd | Fast-forwards the main checkout, sweeps landed worktrees and branches, prunes old `refs/safety/` snapshots |

`../harness/hooks/lib/cmdline.sh` is the command-text parser that spend, destroy and merge share.
In this repo the hooks are outside the app, so they find it through `ALETHIA_APP_DIR`, else
`$CLAUDE_PROJECT_DIR`, else `../app` beside this clone. **This clone is not auto-pulled either**:
a fix to a guard here takes effect only once this clone has it (`git -C ../harness pull --ff-only`).

## 7. Where the private truth lives

| Topic | Source |
|---|---|
| **The MVP programme — what is proven, what is next, what is blocked on the maintainer** | **`../harness/PROGRAMME.md`** (its status half is generated by `../harness/scripts/programme-rollup.mjs`, never typed) |
| Running the app, envs, the box | `../harness/skills/box/SKILL.md`, `../harness/infra/sandbox/README.md` |
| Claiming work, the board, the autonomous loop | `../harness/COORDINATION.md` |
| Production QA in the maintainer's browser | `../harness/skills/console-prod-qa/SKILL.md` |
| Populating the prod secret vault (`alethia/prod/env`) — internals generated only if absent, externals merged from an untracked, filled-in copy of the app's `deploy/prod/secrets.local.env.example` | `../harness/scripts/bootstrap-secrets.sh` (run from the app checkout) |
| Installing, probing and removing this half | `../harness/README.md`, `../harness/install.sh` |
