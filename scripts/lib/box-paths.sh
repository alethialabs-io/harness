#!/usr/bin/env bash
# box-paths.sh — where the sandbox-box scripts find the app, the harness and the box's state (#8567).
#
# The box's drivers (scripts/env.sh, scripts/box/, scripts/lib/env-*.sh, infra/sandbox/) moved here
# from the public app. They still work ON the app — `env:push` rsyncs a branch's working tree, `env:up`
# names the env after its branch — so they need three locations the in-tree copy got for free from
# `dirname "$0"/..`:
#
#   box_harness_root  this clone (the directory above scripts/).
#   box_harness_main  the harness MAIN clone: the parent of this clone's git common dir. A box-global
#                     artefact (the scripts shipped to the box, the reap timer's program) comes from
#                     here, never from a feature branch of the harness, for the reason the in-tree copy
#                     shipped them from the app's main checkout. Falls back to box_harness_root.
#   box_app_root      the app working tree the command is ABOUT. In order:
#                       1. $ALETHIA_APP_DIR, when set (CI; an explicit override) — the same first
#                          choice as `app_root` in hooks/lib/cmdline.sh.
#                       2. the git top level of the current directory, when it is an app checkout.
#                          `pnpm env:*` reaches this file through the public shim
#                          (`scripts/harness.sh`), which exec's it with the caller's cwd — the branch's
#                          own worktree. This MUST come before $CLAUDE_PROJECT_DIR: that names the main
#                          checkout even in a worktree session, and `env:push` from a worktree would
#                          otherwise ship dev's tree into the branch's env.
#                       3. $CLAUDE_PROJECT_DIR (a session's main checkout).
#                       4. ../app beside this clone — the layout install.sh assumes.
#
# An "app checkout" is a directory holding pnpm-workspace.yaml and apps/console/package.json — both
# public, and present on every branch old enough to still be checked out (scripts/harness.sh is not:
# it arrived with #8088, and a worktree branched before it must still resolve to ITSELF, not fall
# through to the main checkout).
#
# Usage (source it):  . scripts/lib/box-paths.sh ; ROOT="$(box_app_root)"

# _box_is_app <dir> — true when <dir> looks like an alethialabs app checkout.
_box_is_app() {
	[ -n "${1:-}" ] && [ -f "$1/pnpm-workspace.yaml" ] && [ -f "$1/apps/console/package.json" ]
}

# box_harness_root — print this harness clone's root (absolute, physical).
box_harness_root() {
	(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)
}

# box_harness_main — print the harness main clone (the parent of the git common dir), else this clone.
box_harness_main() {
	local here common
	here="$(box_harness_root)"
	common="$(git -C "$here" rev-parse --path-format=absolute --git-common-dir 2>/dev/null || true)"
	case "$common" in
	*/.git) (cd "${common%/.git}" 2>/dev/null && pwd -P) || printf '%s' "$here" ;;
	*) printf '%s' "$here" ;;
	esac
}

# box_app_root — print the app working tree this command acts on; return 1 when none is found.
box_app_root() {
	local top cand
	if [ -n "${ALETHIA_APP_DIR:-}" ]; then
		(cd "$ALETHIA_APP_DIR" 2>/dev/null && pwd) || return 1
		return 0
	fi
	top="$(git rev-parse --show-toplevel 2>/dev/null || true)"
	if _box_is_app "$top"; then
		printf '%s' "$top"
		return 0
	fi
	for cand in "${CLAUDE_PROJECT_DIR:-}" "$(box_harness_main)/../app"; do
		if _box_is_app "$cand"; then
			(cd "$cand" && pwd)
			return 0
		fi
	done
	return 1
}
