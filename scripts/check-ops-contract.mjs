// check-ops-contract.mjs — the private docs must describe a harness and an app that EXIST.
//
// The harness-side counterpart of the app's `pnpm check:docs-contract` (scripts/check-docs-contract.mjs
// there), for the docs this repo owns (#7975, R3). CLAUDE.ops.md is loaded into every maintainer
// session, so a wrong path in it costs a wrong ACTION. Same rules, re-rooted for two trees:
//
//   1. every backticked path exists — `../harness/<p>` in THIS clone, anything else in the app
//      checkout ($ALETHIA_APP_DIR, default ../app beside this clone);
//   2. every `pnpm <script>` named is a script in the app's root package.json (the public shim
//      `scripts/harness.sh` keeps env:*, creds, spend:status and backups:ls there);
//   3. no doc recommends a command the runtime guard blocks — decided by ASKING the guard
//      (this clone's hooks/guard-runtime.sh), so the doc and the guard cannot drift apart;
//   4. no doc recommends `gh pr merge --admin` or a push to main/staging;
//   5. every hooks/*.sh in this clone is named in CLAUDE.ops.md, and every hook it names exists.
//
// Only inline code spans are read; fenced blocks are illustrative. A sentence that says a path is
// gone, or a paragraph that says a command is blocked/never/refused, is documenting the rule and is
// not reported — the same two suppressions, with the same vocabularies, as the app's check.
//
// Usage:  node scripts/check-ops-contract.mjs [--self-test]
// Exit:   0 clean · 1 a violation (or a self-test case failed) · 3 the app checkout is missing.

import { execFileSync } from "node:child_process";
import { existsSync, readdirSync, readFileSync } from "node:fs";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";

const HARNESS = resolve(dirname(fileURLToPath(import.meta.url)), "..");
const APP = process.env.ALETHIA_APP_DIR ? resolve(process.env.ALETHIA_APP_DIR) : resolve(HARNESS, "../app");
const DOCS = ["CLAUDE.ops.md", "README.md"];
const GUARD = join(HARNESS, "hooks/guard-runtime.sh");

if (!existsSync(join(APP, "package.json"))) {
	console.error(`check-ops-contract: no app checkout at ${APP} (set ALETHIA_APP_DIR). Refusing to call the docs clean unchecked.`);
	process.exit(3);
}

const PATH_GONE =
	/\b(retired|removed|renamed|deleted|dropped|no longer exists?|superseded|used to (be|live)|was replaced)\b/i;
const CMD_PROHIBITED =
	/\b(block\w*|forbidden|never|don'?t|do NOT|refus\w*|instead of|rather than|is dead|are dead|deny|denies|denied|prohibit\w*|may not|cannot be undone)\b/i;
const INLINE = /`([^`\n]+)`/g;

// App paths are checked against what the app TRACKS, not what is on this disk: a maintainer's
// checkout holds untracked files (settings.local.json) that CI's does not, and a check that passes
// locally and fails in CI is answering a different question in each place.
const appTracked = new Set();
try {
	for (const f of execFileSync("git", ["ls-files"], { cwd: APP, encoding: "utf8", maxBuffer: 64 * 1024 * 1024 }).split("\n")) {
		if (!f) continue;
		const parts = f.split("/");
		for (let i = 1; i <= parts.length; i++) appTracked.add(parts.slice(0, i).join("/"));
	}
} catch {
	console.error(`check-ops-contract: cannot list the files ${APP} tracks (not a git checkout?).`);
	process.exit(3);
}
// Untracked by design: install.sh writes these into the app, and the docs must name them.
const WRITTEN_BY_INSTALL = new Set([".claude/settings.local.json", "CLAUDE.local.md"]);

/** Does a doc path exist: `../harness/…` on this clone's disk, anything else tracked by the app. */
function docPathExists(p) {
	const clean = p.replace(/\/$/, "");
	if (clean.startsWith("../harness/")) return existsSync(join(HARNESS, clean.slice("../harness/".length)));
	return appTracked.has(clean) || WRITTEN_BY_INSTALL.has(clean);
}

/** A token that names a file or directory (not a glob, placeholder, URL, scope or shell). */
function looksLikePath(s) {
	if (!s.includes("/")) return false;
	if (/^(https?:|mailto:|\/\/|~|\$)/.test(s)) return false;
	if (/[ <>|$*()?"'\\]/.test(s)) return false;
	if (s.startsWith("@")) return false;
	if (s.startsWith("../") && !s.startsWith("../harness/")) return false;
	if (s.startsWith("refs/")) return false;
	if (!/^(\.\.\/harness\/)?[\w.@-]+(\/[\w.@-]+)+\/?$/.test(s)) return false;
	// An app path must start at a real top-level entry, as in the app's check: `owner/repo` and
	// `app/<bot>` are names, not paths.
	return s.startsWith("../harness/") || appTracked.has(s.split("/")[0]);
}

/** Does this clone's guard-runtime.sh block the command? null when the guard is absent. */
function guardBlocks(cmd) {
	if (!existsSync(GUARD)) return null;
	try {
		execFileSync("bash", [GUARD], {
			input: JSON.stringify({ tool_name: "Bash", tool_input: { command: cmd } }),
			env: { ...process.env, ALETHIA_LOCAL_DEV: "" },
			stdio: ["pipe", "ignore", "ignore"],
		});
		return false;
	} catch (e) {
		return e.status === 2;
	}
}

/** The app's root package.json script names. */
function appScripts() {
	try {
		return new Set(Object.keys(JSON.parse(readFileSync(join(APP, "package.json"), "utf8")).scripts ?? {}));
	} catch {
		return new Set();
	}
}

/** The lines of a doc with fenced blocks blanked, numbering intact. */
function withoutFences(text) {
	let fence = false;
	return text.split("\n").map((l) => {
		if (/^\s*```/.test(l)) {
			fence = !fence;
			return "";
		}
		return fence ? "" : l;
	});
}

/** Map each line to the paragraph (contiguous non-blank lines) around it. */
function paragraphs(lines) {
	const ctx = new Array(lines.length).fill("");
	let start = 0;
	for (let i = 0; i <= lines.length; i++) {
		if (i === lines.length || lines[i].trim() === "") {
			const para = lines.slice(start, i).join(" ");
			for (let j = start; j < i; j++) ctx[j] = para;
			start = i + 1;
		}
	}
	return ctx;
}

/** The sentence around a token, for PATH_GONE. */
function sentenceAround(line, token) {
	// The token as a WHOLE token: `scripts/x.sh` must not match inside `../harness/scripts/x.sh`
	// earlier on the line, or the sentence read is the wrong one (a row naming both the harness copy
	// and the app path it was deleted from read as "not gone").
	let i = -1;
	for (let k = line.indexOf(token); k >= 0; k = line.indexOf(token, k + 1)) {
		if (k === 0 || !/[A-Za-z0-9_.\/-]/.test(line[k - 1])) {
			i = k;
			break;
		}
	}
	if (i < 0) return line;
	const start = Math.max(0, line.lastIndexOf(". ", i - 1) + 1);
	const end = line.indexOf(". ", i + token.length);
	return line.slice(start, end < 0 ? line.length : end + 1);
}

/**
 * Check one doc's text. Returns its violations and the hook basenames it names.
 * @param {string} name label for the report
 * @param {string} text the doc
 * @param {Set<string>} scripts the app's root scripts
 */
export function checkDoc(name, text, scripts) {
	const failures = [];
	const hooks = new Set();
	const lines = withoutFences(text);
	const ctx = paragraphs(lines);
	lines.forEach((line, i) => {
		for (const m of line.matchAll(INLINE)) {
			const tok = m[1].trim();
			const fail = (msg) => failures.push(`${name}:${i + 1}  ${msg}`);
			for (const h of tok.matchAll(/\.\.\/harness\/hooks\/([\w-]+\.sh)/g)) hooks.add(h[1]);
			if (looksLikePath(tok) && !PATH_GONE.test(sentenceAround(line, tok)) && !docPathExists(tok))
				fail(`path does not exist: ${tok}`);
			const pnpm = tok.includes("*") ? null : tok.match(/^!?\s*pnpm\s+([\w:.-]+)/);
			if (pnpm && !/^(install|add|remove|dlx|exec|run|store|why|ls|-)/.test(pnpm[1]) && scripts.size && !scripts.has(pnpm[1]))
				fail(`pnpm ${pnpm[1]}: no such script in the app's root package.json`);
			const negated = CMD_PROHIBITED.test(ctx[i] || line);
			if (!negated && /^(pnpm|npx|next|turbo|docker)\s/.test(tok) && guardBlocks(tok) === true)
				fail(`recommends a command guard-runtime.sh BLOCKS: ${tok}`);
			if (!negated && /gh\s+pr\s+merge[^`]*--admin/.test(tok)) fail(`recommends \`gh pr merge --admin\`: ${tok}`);
			if (!negated && /git\s+push[^`]*\s(main|staging)\b/.test(tok)) fail(`recommends pushing to a protected branch: ${tok}`);
		}
	});
	return { failures, hooks };
}

/** Rule 5: every hook on disk is named in CLAUDE.ops.md, and every named hook exists. */
export function checkHooks(onDisk, named) {
	const out = [];
	for (const h of onDisk) if (!named.has(h)) out.push(`hooks/${h} gates tool calls but CLAUDE.ops.md never names \`../harness/hooks/${h}\``);
	for (const h of named) if (!onDisk.includes(h)) out.push(`CLAUDE.ops.md names ../harness/hooks/${h}, which does not exist`);
	return out;
}

if (process.argv.includes("--self-test")) {
	// Each defect planted once; a case passes only when the check REPORTS it (or, for the clean
	// controls, reports nothing). An always-green check would fail every planted case.
	const scripts = appScripts();
	const one = (text) => checkDoc("fixture", text, scripts).failures.length;
	const cases = [
		["a missing app path is reported", one("See `apps/console/microfrontends.json`.") === 1],
		["a real app path is clean", one("See `package.json` and `scripts/harness.sh`.") === 0],
		["a missing harness path is reported", one("Read `../harness/skills/nope/SKILL.md`.") === 1],
		["a real harness path is clean", one("Read `../harness/hooks/guard-spend.sh`.") === 0],
		["an unknown pnpm script is reported", one("Run `pnpm env:nope`.") === 1],
		["a real pnpm script is clean", one("Run `pnpm env:status`.") === 0],
		["a maintainer `! pnpm` form is read", one("Run `! pnpm creds:nope --set x`.") === 1],
		["a blocked command is reported", guardBlocks("pnpm dev:up") === true && one("Start it with `pnpm dev:up`.") === 1],
		["prohibition prose suppresses it", one("This blocks `pnpm dev:up` on the Mac.") === 0],
		["--admin is reported", one("Merge with `gh pr merge 1 --admin`.") === 1],
		["a push to main is reported", one("Then `git push origin main`.") === 1],
		["a path said to be gone is suppressed", one("The `infra/fleet-aws` stack was retired.") === 0],
		["a gone path is read at its own occurrence, not inside a longer path", one("Run `../harness/scripts/check-ops-contract.mjs` from here. Its app copy `scripts/check-ops-contract.mjs` was deleted.") === 0],
		["a fenced block is not read", one("```\npnpm env:nope\n```") === 0],
		["globs and placeholders are not paths", one("`apps/*/package.json` and `scripts/<x>.sh`") === 0],
		["an owner/repo name is not a path", one("`alethialabs-io/alethialabs` and `app/alethia-labs-ci`") === 0],
		["a missing file under a real top-level dir is still reported", one("`scripts/nope-not-here.sh`") === 1],
		["a file install.sh writes is not reported", one("`.claude/settings.local.json` and `CLAUDE.local.md`") === 0],
		["an untracked app file is reported", one("`.claude/settings.local.json.bak`") === 1],
		["an undocumented hook is reported", checkHooks(["guard-x.sh"], new Set()).length === 1],
		["a named hook that is absent is reported", checkHooks([], new Set(["guard-y.sh"])).length === 1],
		["a documented hook is clean", checkHooks(["guard-x.sh"], new Set(["guard-x.sh"])).length === 0],
	];
	let bad = 0;
	for (const [name, ok] of cases) {
		if (ok) console.log(`  ✓ ${name}`);
		else {
			console.error(`  ✗ ${name}`);
			bad++;
		}
	}
	console.log(`check-ops-contract --self-test: ${cases.length - bad}/${cases.length} passed`);
	process.exit(bad ? 1 : 0);
}

const scripts = appScripts();
const failures = [];
let named = new Set();
for (const doc of DOCS) {
	const p = join(HARNESS, doc);
	if (!existsSync(p)) {
		failures.push(`${doc} is missing`);
		continue;
	}
	const r = checkDoc(doc, readFileSync(p, "utf8"), scripts);
	failures.push(...r.failures);
	if (doc === "CLAUDE.ops.md") named = r.hooks;
}
const onDisk = readdirSync(join(HARNESS, "hooks")).filter((f) => f.endsWith(".sh"));
failures.push(...checkHooks(onDisk, named));

if (failures.length) {
	console.error(`✗ check-ops-contract: ${failures.length} violation(s) (app: ${APP})`);
	for (const f of failures) console.error(`  ${f}`);
	process.exit(1);
}
console.log(`✓ check-ops-contract: ${DOCS.join(", ")} name only paths, scripts and hooks that exist (app: ${APP})`);
