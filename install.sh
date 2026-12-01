#!/usr/bin/env bash
# install.sh — load the private harness into an app checkout, or take it out again (#7975, R1).
#
# It writes ONLY paths the app does not track, and changes nothing it did not add:
#
#   1. <app>/.claude/settings.local.json — MERGES settings.fragment.json into it (hook registrations
#      for the private guards, and the private allow rules). Existing keys, rules and hooks are kept.
#      The file is backed up first, to ~/.alethia/backups/harness-install/<UTC ts>/, whenever it
#      is about to change.
#   2. <app>/.claude/skills/<name> symlinks to this clone's skills/<name> (box, console-prod-qa,
#      foundry, decompose, alethia-design), plus the matching <app>/.agents/skills/<name> links for Codex. A name
#      the app still carries IN-TREE is skipped and reported: the in-tree copy stays authoritative
#      until the public deletion PR removes it; re-run this afterwards.
#   3. <app>/CLAUDE.local.md — one line, `@../harness/CLAUDE.ops.md`. An existing file is appended
#      to, never replaced.
#   4. <app>/.git/info/exclude — a marked block listing 2 and 3, so `git add -A` in the main
#      checkout can never pick them up (the public .gitignore does not cover them yet).
#
# What it added is recorded in <this clone>/.install-state.json (gitignored), so --uninstall
# removes exactly that: the hooks whose command points into this clone, the allow rules it added,
# the links it created, the line it wrote, the exclude block. Idempotent both ways: a second run
# reports "nothing to change" and writes nothing.
#
# Usage:  ./install.sh [--app-dir DIR] [--dry-run]
#         ./install.sh [--app-dir DIR] [--dry-run] --uninstall
#         ./install.sh --self-test            # against scratch checkouts in a tmpdir only
#
#   --app-dir DIR  the app checkout (default: ../app beside this clone). Use the MAIN checkout;
#                  hooks resolve through $CLAUDE_PROJECT_DIR, which is the main checkout even for
#                  sessions working in a worktree.
#   --dry-run      print every change it would make and make none (no backup, no state file).
#
# Exit: 0 done (or nothing to do) · 1 a step refused · 64 usage.
set -euo pipefail

_self="${BASH_SOURCE[0]}"
HARNESS="$(cd "$(dirname "$_self")" && pwd -P)"

# usage — print the header's usage lines and exit 64.
usage() {
	sed -n '/^# Usage:/,/^# Exit:/p' "$_self" | sed 's/^# \{0,1\}//' >&2
	exit 64
}

# run_installer <harness> <mode> <app> <dry> — the merge/link/write logic, in Python for the JSON.
run_installer() {
	python3 - "$@" <<'PY'
import datetime, json, os, shutil, sys

harness, mode, app, dry = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4] == "1"
SKILLS = ["box", "console-prod-qa", "foundry", "decompose", "alethia-design"]
STATE = os.path.join(harness, ".install-state.json")
BEGIN = "# >>> alethia harness (install.sh) — do not edit >>>"
END = "# <<< alethia harness (install.sh) <<<"
changes = []
notes = []


def say(kind, what):
    changes.append(f"{kind:<8} {what}")


def die(msg):
    print(f"install.sh: {msg}", file=sys.stderr)
    sys.exit(1)


def real(p):
    return os.path.realpath(p)


if not os.path.isfile(os.path.join(app, ".claude", "settings.json")):
    die(f"{app} is not an app checkout (no .claude/settings.json).")
if not os.path.isfile(os.path.join(harness, "settings.fragment.json")):
    die(f"{harness}/settings.fragment.json is missing.")

beside = real(os.path.join(app, "..", "harness")) == real(harness)
# How the app reaches this clone: relative when it sits beside the app (the layout the public
# shim and the Codex adapter assume), else absolute.
hooks_base = "$CLAUDE_PROJECT_DIR/../harness" if beside else harness
import_line = "@../harness/CLAUDE.ops.md" if beside else f"@{os.path.join(harness, 'CLAUDE.ops.md')}"


def skill_target(name, depth):
    return os.path.join(*([".."] * depth), "harness", "skills", name) if beside else os.path.join(harness, "skills", name)


def git_common_dir():
    dot = os.path.join(app, ".git")
    if os.path.isdir(dot):
        return dot
    if os.path.isfile(dot):  # a linked worktree: follow gitdir, then commondir
        with open(dot) as f:
            gd = f.read().split("gitdir:", 1)[1].strip()
        gd = gd if os.path.isabs(gd) else os.path.join(app, gd)
        cd = os.path.join(gd, "commondir")
        if os.path.isfile(cd):
            with open(cd) as f:
                c = f.read().strip()
            return os.path.normpath(c if os.path.isabs(c) else os.path.join(gd, c))
        return gd
    return None


def load_state():
    if os.path.isfile(STATE):
        with open(STATE) as f:
            return json.load(f)
    return {}


def write_text(path, text):
    if dry:
        return
    tmp = path + ".install-tmp"
    with open(tmp, "w") as f:
        f.write(text)
    os.replace(tmp, path)


def backup(path):
    if dry or not os.path.exists(path):
        return None
    ts = datetime.datetime.now(datetime.timezone.utc).strftime("%Y%m%dT%H%M%SZ")
    d = os.path.join(os.path.expanduser("~"), ".alethia", "backups", "harness-install", ts)
    os.makedirs(d, exist_ok=True)
    shutil.copy2(path, os.path.join(d, os.path.basename(path)))
    with open(os.path.join(d, "MANIFEST"), "w") as f:
        f.write(f"harness install.sh ({mode}) backed up {path} before changing it.\n"
                f"Restore: cp '{os.path.join(d, os.path.basename(path))}' '{path}'\n")
    return d


def ours(cmd):
    return isinstance(cmd, str) and f"{hooks_base}/hooks/" in cmd


# ── 1. settings.local.json ───────────────────────────────────────────────────────────────────
settings_path = os.path.join(app, ".claude", "settings.local.json")
before_text = None
if os.path.exists(settings_path):
    with open(settings_path) as f:
        before_text = f.read()
    try:
        settings = json.loads(before_text) if before_text.strip() else {}
    except json.JSONDecodeError as e:
        die(f"{settings_path} is not valid JSON ({e}); refusing to merge into it.")
    if not isinstance(settings, dict):
        die(f"{settings_path} is not a JSON object; refusing to merge into it.")
else:
    settings = {}

with open(os.path.join(harness, "settings.fragment.json")) as f:
    fragment = json.loads(f.read().replace("@HARNESS@", hooks_base))
state = load_state()
added_allow = list(state.get("added_allow", []))

if mode == "install":
    allow = settings.setdefault("permissions", {}).setdefault("allow", [])
    for rule in fragment.get("permissions", {}).get("allow", []):
        if rule not in allow:
            allow.append(rule)
            added_allow.append(rule)
            say("allow", rule)
    hooks = settings.setdefault("hooks", {})
    for event, groups in fragment.get("hooks", {}).items():
        have = hooks.setdefault(event, [])
        for group in groups:
            matcher = group.get("matcher")
            target = next((g for g in have if g.get("matcher") == matcher), None)
            if target is None:
                target = {"matcher": matcher} if matcher is not None else {}
                target["hooks"] = []
                have.append(target)
            present = {h.get("command") for h in target.setdefault("hooks", [])}
            for h in group["hooks"]:
                if h["command"] not in present:
                    target["hooks"].append(h)
                    say("hook", f"{event}{'[' + matcher + ']' if matcher else ''} {h['command']}")
else:  # uninstall
    perms = settings.get("permissions", {})
    allow = perms.get("allow", [])
    for rule in list(added_allow):
        if rule in allow:
            allow.remove(rule)
            say("unallow", rule)
        added_allow.remove(rule)
    if "allow" in perms and not perms["allow"]:
        del perms["allow"]
    if "permissions" in settings and not settings["permissions"]:
        del settings["permissions"]
    hooks = settings.get("hooks", {})
    for event in list(hooks):
        for group in list(hooks[event]):
            for h in list(group.get("hooks", [])):
                if ours(h.get("command")):
                    group["hooks"].remove(h)
                    say("unhook", f"{event} {h['command']}")
            if not group.get("hooks"):
                hooks[event].remove(group)
        if not hooks[event]:
            del hooks[event]
    if "hooks" in settings and not settings["hooks"]:
        del settings["hooks"]

after_text = json.dumps(settings, indent=2) + "\n"
settings_changed = before_text is None and bool(settings) or (
    before_text is not None and json.loads(before_text or "{}") != settings)
if settings_changed:
    if before_text is not None:
        d = backup(settings_path)
        say("backup", f"{settings_path} -> {d or '~/.alethia/backups/harness-install/<UTC ts>/'}")
    if settings or before_text is not None:
        write_text(settings_path, after_text)
        say("write", settings_path)

# ── 2. skill links ───────────────────────────────────────────────────────────────────────────
links = list(state.get("links", []))
plans = []
for n in SKILLS:
    plans.append((os.path.join(app, ".claude", "skills", n), skill_target(n, 3), n))
    plans.append((os.path.join(app, ".agents", "skills", n), os.path.join("..", "..", ".claude", "skills", n), n))
if mode == "install":
    for path, target, n in plans:
        if os.path.islink(path) and os.readlink(path) == target:
            continue
        if os.path.lexists(path):
            if path.endswith(os.path.join(".agents", "skills", n)) and real(path) == real(os.path.join(app, ".claude", "skills", n)):
                continue  # the app's own tracked link, already pointing at the right place
            notes.append(f"skip     {path} exists in the app (in-tree copy stays authoritative until the public deletion PR; re-run after it)")
            continue
        if path.endswith(os.path.join(".agents", "skills", n)) and not os.path.isdir(os.path.dirname(path)):
            notes.append(f"skip     {path}: no .agents/skills in this app")
            continue
        say("link", f"{path} -> {target}")
        if not dry:
            os.symlink(target, path)
        links.append(path)
else:
    for path in list(links):
        if os.path.islink(path):
            say("unlink", path)
            if not dry:
                os.unlink(path)
        links.remove(path)

# ── 3. CLAUDE.local.md ───────────────────────────────────────────────────────────────────────
local_md = os.path.join(app, "CLAUDE.local.md")
local_state = state.get("claude_local")  # "created" | "appended" | None
if mode == "install":
    if not os.path.exists(local_md):
        say("write", f"{local_md} = {import_line}")
        write_text(local_md, import_line + "\n")
        local_state = "created"
    else:
        with open(local_md) as f:
            text = f.read()
        if import_line not in text.splitlines():
            say("append", f"{local_md} += {import_line}")
            write_text(local_md, text + ("" if text.endswith("\n") or not text else "\n") + import_line + "\n")
            local_state = local_state or "appended"
else:
    if local_state and os.path.exists(local_md):
        with open(local_md) as f:
            text = f.read()
        kept = [l for l in text.splitlines() if l != import_line]
        if local_state == "created" and not any(l.strip() for l in kept):
            say("remove", local_md)
            if not dry:
                os.unlink(local_md)
        elif len(kept) != len(text.splitlines()):
            say("edit", f"{local_md} -= {import_line}")
            write_text(local_md, "\n".join(kept) + ("\n" if kept else ""))
    local_state = None

# ── 4. .git/info/exclude ─────────────────────────────────────────────────────────────────────
common = git_common_dir()
if common:
    excl = os.path.join(common, "info", "exclude")
    text = open(excl).read() if os.path.exists(excl) else ""
    lines = text.splitlines()
    if BEGIN in lines and END in lines:
        i, j = lines.index(BEGIN), lines.index(END)
        stripped = lines[:i] + lines[j + 1:]
    else:
        stripped = lines
    if mode == "install":
        block = [BEGIN, "/CLAUDE.local.md"] + [f"/.claude/skills/{n}" for n in SKILLS] + [f"/.agents/skills/{n}" for n in SKILLS] + [END]
        new = stripped + block
    else:
        new = stripped
    if new != lines:
        say("exclude", f"{excl} ({'add' if mode == 'install' else 'remove'} the harness block)")
        if not dry:
            os.makedirs(os.path.dirname(excl), exist_ok=True)
            write_text(excl, "\n".join(new) + ("\n" if new else ""))
else:
    notes.append(f"skip     {app} has no .git; the exclude block was not written")

# ── state + report ───────────────────────────────────────────────────────────────────────────
if not dry:
    if mode == "install":
        new_state = {"app": real(app), "hooks_base": hooks_base, "added_allow": added_allow,
                     "links": links, "claude_local": local_state}
        if new_state != state:
            with open(STATE, "w") as f:
                json.dump(new_state, f, indent=2)
                f.write("\n")
    elif os.path.exists(STATE):
        os.unlink(STATE)

print(f"install.sh {mode}{' --dry-run' if dry else ''}: app={app} harness={harness} ({'beside' if beside else 'absolute paths'})")
for c in changes:
    print(("would " if dry else "") + c)
for n in notes:
    print(n)
if not changes:
    print("nothing to change")
PY
}

# self_test — install, re-install, dry-run and uninstall against scratch checkouts; the exit code is the test.
self_test() {
	local tmp fails=0 out h a
	tmp="$(cd "$(mktemp -d)" && pwd -P)"
	ST_TMP="$tmp"
	trap 'rm -rf "$ST_TMP"' EXIT
	export HOME="$tmp/home"
	mkdir -p "$HOME"

	# scratch <root> — a fake app beside a copy of this harness, with a pre-existing local settings
	# file, one skill still in-tree (console-prod-qa) and the .agents/skills directory.
	scratch() {
		local r="$1"
		mkdir -p "$r/app/.claude/skills/console-prod-qa" "$r/app/.claude/skills/alethia-design" "$r/app/.agents/skills" "$r/harness/skills"
		git -C "$r/app" init -q
		echo '{}' >"$r/app/.claude/settings.json"
		printf '%s\n' '{"permissions":{"allow":["Bash(ls:*)","Bash(pnpm wt:who:*)"],"deny":["Read(x)"]},"model":"keep-me"}' >"$r/app/.claude/settings.local.json"
		echo 'in-tree' >"$r/app/.claude/skills/console-prod-qa/SKILL.md"
		ln -s ../../.claude/skills/console-prod-qa "$r/app/.agents/skills/console-prod-qa"
		# alethia-design: still in-tree in the public app, with its tracked Codex link, as at dev today.
		echo 'in-tree' >"$r/app/.claude/skills/alethia-design/SKILL.md"
		ln -s ../../.claude/skills/alethia-design "$r/app/.agents/skills/alethia-design"
		cp "$HARNESS/install.sh" "$HARNESS/settings.fragment.json" "$HARNESS/CLAUDE.ops.md" "$r/harness/"
		for s in box console-prod-qa foundry decompose alethia-design; do mkdir -p "$r/harness/skills/$s" && echo "$s" >"$r/harness/skills/$s/SKILL.md"; done
	}
	# tree_hash <dir> — a digest of every path, link target and file content under <dir>.
	tree_hash() {
		(cd "$1" && find . -path ./.git/objects -prune -o -print | LC_ALL=C sort | while read -r p; do
			if [ -L "$p" ]; then echo "L $p $(readlink "$p")"; elif [ -f "$p" ]; then echo "F $p $(cksum <"$p")"; else echo "D $p"; fi
		done) | cksum
	}
	check() { # <name> <command…> — the command's status is the assertion.
		local name="$1"
		shift
		if "$@" >/dev/null 2>&1; then echo "✓ $name"; else
			echo "✗ $name"
			fails=$((fails + 1))
		fi
	}
	jqs() { python3 -c "import json,sys; d=json.load(open(sys.argv[1])); sys.exit(0 if eval(sys.argv[2]) else 1)" "$@"; }

	scratch "$tmp/s1"
	h="$tmp/s1/harness"
	a="$tmp/s1/app"
	local orig before
	orig="$(cat "$a/.claude/settings.local.json")"
	before="$(tree_hash "$tmp/s1")"

	out="$(bash "$h/install.sh" --app-dir "$a" --dry-run)"
	check "dry-run changes nothing in app or harness" test "$(tree_hash "$tmp/s1")" = "$before"
	check "dry-run writes no backup" test ! -e "$HOME/.alethia"
	check "dry-run names the settings merge" grep -q 'would write .*settings.local.json' <<<"$out"
	check "dry-run names the box link" grep -q 'would link .*skills/box' <<<"$out"
	check "dry-run names CLAUDE.local.md" grep -q 'would write .*CLAUDE.local.md = @../harness/CLAUDE.ops.md' <<<"$out"

	out="$(bash "$h/install.sh" --app-dir "$a")"
	check "install keeps the existing allow rules" jqs "$a/.claude/settings.local.json" '"Bash(ls:*)" in d["permissions"]["allow"]'
	check "install keeps the existing deny rules" jqs "$a/.claude/settings.local.json" 'd["permissions"]["deny"]==["Read(x)"]'
	check "install keeps unrelated keys" jqs "$a/.claude/settings.local.json" 'd["model"]=="keep-me"'
	check "install does not duplicate a rule already present" jqs "$a/.claude/settings.local.json" 'd["permissions"]["allow"].count("Bash(pnpm wt:who:*)")==1'
	check "install registers guard-spend relative to the project dir" jqs "$a/.claude/settings.local.json" 'any("$CLAUDE_PROJECT_DIR/../harness/hooks/guard-spend.sh" in h["command"] for g in d["hooks"]["PreToolUse"] for h in g["hooks"])'
	check "install registers SessionEnd cleanup" jqs "$a/.claude/settings.local.json" 'any("session-cleanup.sh\" --quick" in h["command"] for g in d["hooks"]["SessionEnd"] for h in g["hooks"])'
	local bak
	bak="$(find "$HOME/.alethia/backups/harness-install" -name settings.local.json 2>/dev/null | head -1 || true)"
	check "install backed up the old settings first" test -n "$bak" -a "$(cat "${bak:-/dev/null}")" = "$orig"
	check "install linked box relatively" test "$(readlink "$a/.claude/skills/box")" = ../../../harness/skills/box
	check "the box link resolves" test -f "$a/.claude/skills/box/SKILL.md"
	check "install linked the Codex box entry" test -f "$a/.agents/skills/box/SKILL.md"
	check "install skipped the in-tree console-prod-qa" grep -q 'skip .*console-prod-qa exists in the app' <<<"$out"
	check "the in-tree console-prod-qa is untouched" test "$(cat "$a/.claude/skills/console-prod-qa/SKILL.md")" = in-tree
	check "install skipped the in-tree alethia-design" grep -q 'skip .*/.claude/skills/alethia-design exists in the app' <<<"$out"
	check "the in-tree alethia-design is untouched" test "$(cat "$a/.claude/skills/alethia-design/SKILL.md")" = in-tree -a ! -L "$a/.claude/skills/alethia-design"
	check "install wrote CLAUDE.local.md" test "$(cat "$a/CLAUDE.local.md")" = "@../harness/CLAUDE.ops.md"
	check "install added the exclude block" grep -qx '/CLAUDE.local.md' "$a/.git/info/exclude"
	check "git status does not show what install wrote" test -z "$(git -C "$a" status --porcelain --untracked-files=all -- CLAUDE.local.md .claude/skills/box .agents/skills/box)"

	local mid nb
	mid="$(tree_hash "$tmp/s1")"
	nb="$(find "$HOME/.alethia/backups/harness-install" -name settings.local.json | wc -l | tr -d ' ')"
	out="$(bash "$h/install.sh" --app-dir "$a")"
	check "a second install reports nothing to change" grep -q 'nothing to change' <<<"$out"
	check "a second install recognises its own links (no skip note)" bash -c "! grep -q 'skip .*skills/box' <<<\"\$1\"" _ "$out"
	check "a second install writes nothing" test "$(tree_hash "$tmp/s1")" = "$mid"
	check "a second install takes no second backup" test "$(find "$HOME/.alethia/backups/harness-install" -name settings.local.json | wc -l | tr -d ' ')" = "$nb"

	out="$(bash "$h/install.sh" --app-dir "$a" --uninstall --dry-run)"
	check "uninstall --dry-run changes nothing" test "$(tree_hash "$tmp/s1")" = "$mid"
	check "uninstall --dry-run names the unhook" grep -q 'would unhook' <<<"$out"

	bash "$h/install.sh" --app-dir "$a" --uninstall >/dev/null
	check "uninstall restores the settings exactly (as JSON)" python3 -c "import json,sys; sys.exit(0 if json.load(open(sys.argv[1]))==json.loads(sys.argv[2]) else 1)" "$a/.claude/settings.local.json" "$orig"
	check "uninstall removes the links" test ! -L "$a/.claude/skills/box" -a ! -L "$a/.agents/skills/box"
	check "uninstall keeps the in-tree skill and its tracked link" test -f "$a/.claude/skills/console-prod-qa/SKILL.md" -a -L "$a/.agents/skills/console-prod-qa"
	check "uninstall keeps the in-tree alethia-design and its tracked link" test -f "$a/.claude/skills/alethia-design/SKILL.md" -a -L "$a/.agents/skills/alethia-design"
	check "uninstall removes the CLAUDE.local.md it created" test ! -e "$a/CLAUDE.local.md"
	check "uninstall removes the exclude block" bash -c "! grep -q 'alethia harness' '$a/.git/info/exclude'"
	check "uninstall removes the state file" test ! -e "$h/.install-state.json"
	out="$(bash "$h/install.sh" --app-dir "$a" --uninstall)"
	check "a second uninstall reports nothing to change" grep -q 'nothing to change' <<<"$out"

	# A CLAUDE.local.md the maintainer already had: appended to, then given back intact.
	scratch "$tmp/s2"
	printf 'my notes\n' >"$tmp/s2/app/CLAUDE.local.md"
	bash "$tmp/s2/harness/install.sh" --app-dir "$tmp/s2/app" >/dev/null
	check "an existing CLAUDE.local.md is appended to" test "$(cat "$tmp/s2/app/CLAUDE.local.md")" = "$(printf 'my notes\n@../harness/CLAUDE.ops.md')"
	bash "$tmp/s2/harness/install.sh" --app-dir "$tmp/s2/app" --uninstall >/dev/null
	check "...and given back intact" test "$(cat "$tmp/s2/app/CLAUDE.local.md")" = "my notes"

	# No settings.local.json at all; a harness that is NOT beside the app gets absolute paths.
	scratch "$tmp/s3"
	rm "$tmp/s3/app/.claude/settings.local.json"
	mv "$tmp/s3/harness" "$tmp/s3/elsewhere"
	bash "$tmp/s3/elsewhere/install.sh" --app-dir "$tmp/s3/app" >/dev/null
	check "a missing settings.local.json is created" test -f "$tmp/s3/app/.claude/settings.local.json"
	check "a harness elsewhere is registered by absolute path" grep -q "$tmp/s3/elsewhere/hooks/guard-merge.sh" "$tmp/s3/app/.claude/settings.local.json"
	check "a harness elsewhere imports by absolute path" grep -qx "@$tmp/s3/elsewhere/CLAUDE.ops.md" "$tmp/s3/app/CLAUDE.local.md"
	bash "$tmp/s3/elsewhere/install.sh" --app-dir "$tmp/s3/app" --uninstall >/dev/null
	check "...and uninstalled to an empty settings object" jqs "$tmp/s3/app/.claude/settings.local.json" 'd=={}'

	# After the public deletion PR removes the in-tree alethia-design (its tracked Codex link may
	# still be there): install links it to this clone, and the Codex link resolves through it.
	scratch "$tmp/s5"
	rm -rf "$tmp/s5/app/.claude/skills/alethia-design"
	out="$(bash "$tmp/s5/harness/install.sh" --app-dir "$tmp/s5/app")"
	check "with the in-tree copy gone, alethia-design is linked" test "$(readlink "$tmp/s5/app/.claude/skills/alethia-design")" = ../../../harness/skills/alethia-design
	check "...and resolves to this clone's skill" test "$(cat "$tmp/s5/app/.claude/skills/alethia-design/SKILL.md")" = alethia-design
	check "...and the app's tracked Codex link resolves through it" test "$(cat "$tmp/s5/app/.agents/skills/alethia-design/SKILL.md")" = alethia-design
	check "...with no skip note for it" bash -c "! grep -q 'skip .*alethia-design' <<<\"\$1\"" _ "$out"
	bash "$tmp/s5/harness/install.sh" --app-dir "$tmp/s5/app" --uninstall >/dev/null
	check "...uninstall removes that link and keeps the tracked Codex link" test ! -e "$tmp/s5/app/.claude/skills/alethia-design" -a -L "$tmp/s5/app/.agents/skills/alethia-design"

	# Refusals: a broken settings file is never overwritten; a directory that is not an app is refused.
	scratch "$tmp/s4"
	echo '{broken' >"$tmp/s4/app/.claude/settings.local.json"
	check "invalid settings JSON is refused" bash -c "! bash '$tmp/s4/harness/install.sh' --app-dir '$tmp/s4/app'"
	check "...and left as it was" test "$(cat "$tmp/s4/app/.claude/settings.local.json")" = '{broken'
	check "a non-app directory is refused" bash -c "! bash '$tmp/s4/harness/install.sh' --app-dir '$tmp'"

	if [ "$fails" -gt 0 ]; then
		echo "install.sh --self-test: $fails failed"
		return 1
	fi
	echo "install.sh --self-test: all passed"
}

APP=""
MODE=install
DRY=0
while [ $# -gt 0 ]; do
	case "$1" in
	--app-dir)
		[ $# -ge 2 ] || usage
		APP="$2"
		shift 2
		;;
	--app-dir=*)
		APP="${1#--app-dir=}"
		shift
		;;
	--dry-run)
		DRY=1
		shift
		;;
	--uninstall)
		MODE=uninstall
		shift
		;;
	--self-test)
		self_test
		exit $?
		;;
	-h | --help) usage ;;
	*)
		echo "install.sh: unknown argument '$1'" >&2
		usage
		;;
	esac
done
APP="${APP:-$HARNESS/../app}"
[ -d "$APP" ] || {
	echo "install.sh: no app checkout at $APP (pass --app-dir)" >&2
	exit 1
}
APP="$(cd "$APP" && pwd -P)"
run_installer "$HARNESS" "$MODE" "$APP" "$DRY"
