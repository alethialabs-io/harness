# harness — the private half of the Alethia agent harness

Private. Company operations for the agent fleet that works on
[`alethialabs-io/alethialabs`](https://github.com/alethialabs-io/alethialabs): the spend, deletion,
merge, worktree and runtime guards, the session hooks, the board protocol, the programme ledger,
the credential broker and the maintainer-only skills.

The public repo keeps what a contributor with a fork can use. This repo holds what needs company
access, or names company infrastructure, spend or people. The split and its reasons are design
#7975.

## Layout

It is cloned **beside** the app checkout, at `../harness` relative to it. The public shim
`scripts/harness.sh` (#8088) looks for it there, and so does `install.sh`.

```
~/work/Alethia-Labs/
  app/       # alethialabs-io/alethialabs (main checkout, pinned to dev)
  harness/   # this repo
```

## Status

Bootstrap (R0/R1 of #7975). The in-tree copies in the public repo stay authoritative until
`install.sh` has been run and probed on the maintainer's machine (R2). Until then, nothing here is
loaded by any session.

## What is here

| Path | What it is | Source in the app (copied at `60b0f8ff2`, with history) |
|---|---|---|
| `hooks/` | guard-spend, guard-destroy, guard-merge, guard-worktree, guard-runtime, guard-compose, session-runtime, session-cleanup, `lib/cmdline.sh` | `.claude/hooks/` |
| `skills/box/` | running the app on the sandbox box (renamed from `dev`) | `.claude/skills/dev/` |
| `skills/console-prod-qa/`, `skills/foundry/`, `skills/decompose/` | maintainer-only skills | `.claude/skills/` |
| `skills/alethia-design/` | the Alethia Labs design system skill (copied verbatim at `733ecf74d`, without history; it leaves the public skills marketplace) | `.claude/skills/alethia-design/` (since deleted from the app) |
| `../harness/scripts/env.sh`, `../harness/scripts/box/`, `../harness/scripts/lib/box-paths.sh`, `../harness/infra/sandbox/`, `../harness/.github/workflows/infra-sandbox.yml` | the agents' sandbox box (#8567): its driver (`pnpm env:*` reaches it through the app's `scripts/harness.sh`), the scripts it ships to the box, its self-tests (`scripts/lib/env-*.sh`), its OpenTofu stack and that stack's CI. Copied verbatim at `962b0d6e9`, without history, then made to run from here: `box-paths.sh` finds the app checkout and the state | the same paths (deleted from the app by the #8567 public PR) |
| `../harness/scripts/bootstrap-secrets.sh` | one-time, idempotent population of the prod secret vault `alethia/prod/env`: generates the internal secrets only if absent and merges the externals from an untracked, filled-in copy of the app's `deploy/prod/secrets.local.env.example`. Run from the app checkout; it finds the app through `box-paths.sh`. Copied verbatim from the app (app #8059), then given that lookup | `scripts/bootstrap-secrets.sh` (deleted from the app by the #8059 public PR) |
| `COORDINATION.md` | the board protocol | `.claude/COORDINATION.md` |
| `PROGRAMME.md` | the MVP programme ledger | `PROGRAMME.md` |
| `scripts/` | credential broker, board machinery, programme rollup, backups list | `scripts/` |
| `CLAUDE.ops.md` | the private half of the app's `CLAUDE.md` (draft, R3) | new |
| `settings.fragment.json`, `install.sh` | how a session loads all of the above (R1) | new |

The hooks and scripts carry the minimum change to work from here: a hook finds the app through
`ALETHIA_APP_DIR`, else `$CLAUDE_PROJECT_DIR`, else `../app` beside this clone (`app_root` in
`hooks/lib/cmdline.sh`), and its own scripts at `hooks/../scripts/`. The board scripts default
`GH_REPO` to the public repo, because `gh` would otherwise resolve this clone's remote.

## Install (R2 — on the maintainer's machine, not yet done)

```
./install.sh --dry-run      # print every change, make none
./install.sh                # merge settings, link skills, write CLAUDE.local.md
./install.sh --uninstall    # remove exactly what install added
./install.sh --self-test    # scratch checkouts in a tmpdir only
```

`install.sh` writes only untracked paths in the app: it merges `settings.fragment.json` into
`.claude/settings.local.json` (backed up first to `~/.alethia/backups/harness-install/`), links
`.claude/skills/<name>` and `.agents/skills/<name>` for the private skills (skipping any the app
still carries in-tree), writes `CLAUDE.local.md` = `@../harness/CLAUDE.ops.md`, and lists those in
`.git/info/exclude`. Until the public deletion PRs land, the in-tree hooks stay registered too, so
each guard runs twice; that is harmless.

After installing, probe each guard once (one refusal per guard), and check which of
`CLAUDE.local.md` / `~/.claude/CLAUDE.md` actually loads `CLAUDE.ops.md` in a session.

## CI

`.github/workflows/ci.yml` checks out `alethialabs-io/alethialabs@dev` beside this repo and runs
every self-test and mutation test with `ALETHIA_APP_DIR` pointing at it — on PRs, pushes to
`main`, nightly, and on `repository_dispatch` (`app-workflows-changed`).
