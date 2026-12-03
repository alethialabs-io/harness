#!/usr/bin/env node
// SPDX-FileCopyrightText: 2026 Alethia Labs <legal@alethialabs.io>
// SPDX-License-Identifier: AGPL-3.0-only

// The sandbox box's Go toolchain comes from the app's go.work, never from a literal (#4248).
//
// Moved here from the app's packages/core/compat/go_toolchain_test.go with the box's stack
// (alethialabs#8567). Kept in the app it could only have skipped — infra/sandbox no longer exists
// there — and a check that reports green over nothing is the defect it was written to catch. Here
// both halves exist: this harness's infra/sandbox, and the app checkout CI lays out beside it.
//
// infra/sandbox/templates/cloud-init.yaml.tftpl once carried the literal `go1.24.5` under a comment
// claiming it was "kept in sync with the toolchain the repo's go.work targets"; it was stale the
// day it was written and three minors adrift by #4241. Nothing on the box sets GOTOOLCHAIN, so
// Go's default `auto` papered over it — except with no egress to proxy.golang.org, or with
// GOTOOLCHAIN=local, where `pnpm env:runner` (native mode) cannot build at all.
//
// So the template interpolates ${go_version} and server.tf reads it out of go.work with regex().
// This measures BOTH halves: that the template interpolates rather than hardcodes; that server.tf
// supplies go_version from go.work and defaults a minor-only directive to .0; and that server.tf's
// extraction pattern, RUN HERE against the real go.work, yields the version go.work declares.
//
// The pattern is run with JavaScript's RegExp, not tofu's (Go RE2). That is sound only for the
// constructs both engines read identically, so anything outside a small allowed set — a backslash,
// a lookaround, an inline flag other than a leading (?m) — is refused rather than guessed at.
//
// A missing go.work, template or server.tf is FATAL, never a skip.
//
// Usage:  node scripts/lib/box-go-toolchain-test.mjs [--self-test]
//   The app checkout is $ALETHIA_APP_DIR, else ../app beside this harness clone.

import { existsSync, readFileSync } from "node:fs";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";

const HARNESS = resolve(dirname(fileURLToPath(import.meta.url)), "../..");
const CLOUD_INIT = "infra/sandbox/templates/cloud-init.yaml.tftpl";
const SERVER_TF = "infra/sandbox/server.tf";

/**
 * Translates server.tf's RE2 pattern into a JavaScript RegExp, or explains why it cannot.
 * @param {string} pattern the raw text between the quotes of regex("…", …)
 * @returns {{ re: RegExp } | { error: string }}
 */
export function toJsRegExp(pattern) {
	if (pattern.includes("\\")) {
		return {
			error:
				"contains a backslash. It is lifted as RAW HCL text and HCL unescaping is deliberately not " +
				"re-implemented; write it with [0-9] and [.] so the pattern tofu compiles and the one measured here are the same string.",
		};
	}
	let body = pattern;
	let flags = "";
	if (body.startsWith("(?m)")) {
		body = body.slice(4);
		flags = "m";
	}
	if (/\(\?[^:]/.test(body)) {
		return { error: "uses an inline flag, lookaround or named group that RE2 and JavaScript may read differently." };
	}
	try {
		return { re: new RegExp(body, flags) };
	} catch (e) {
		return { error: `does not compile (${e instanceof Error ? e.message : String(e)}); tofu's regex() would fail at plan time too.` };
	}
}

/**
 * Checks the three files against each other.
 * @param {{ work: string, tmpl: string, server: string }} files go.work, the cloud-init template and server.tf
 * @returns {string[]} one message per failed assertion; empty means the box's toolchain tracks go.work
 */
export function check({ work, tmpl, server }) {
	const errs = [];
	const wm = /^go[ \t]+(\d+\.\d+(?:\.\d+)?)\b/m.exec(work);
	if (!wm) return ["go.work has no `go <version>` directive — this check measured nothing."];
	const want = wm[1];
	if (!/^\d+\.\d+\.\d+$/.test(want)) {
		errs.push(`go.work says \`go ${want}\`; the box's download URL needs a full go1.NN.P (go.dev/dl has no minor-only tarball). Pin the patch in go.work.`);
	}

	// Half one: the template interpolates, it does not hardcode.
	const dls = [...tmpl.matchAll(/https:\/\/go\.dev\/dl\/go(\S+?)\.linux-amd64\.tar\.gz/g)];
	if (dls.length !== 1) {
		errs.push(`${CLOUD_INIT} references the Go tarball ${dls.length} times; this check understands exactly one install.`);
	} else if (dls[0][1] !== "${go_version}") {
		errs.push(`${CLOUD_INIT} installs Go ${JSON.stringify(dls[0][1])} as a LITERAL (go.work says ${want}). Interpolate \${go_version}.`);
	}

	// Half two: server.tf supplies it, out of the app's go.work.
	if (!/^[ \t]*go_version[ \t]*=[ \t]*local\.go_version[ \t]*$/m.test(server)) {
		errs.push(`${SERVER_TF} does not pass \`go_version = local.go_version\` into templatefile(...).`);
	}
	if (!/^[ \t]*go_version[ \t]*=[ \t]*length\(split\("\.",[ \t]*local\.go_directive\)\)[ \t]*==[ \t]*3[ \t]*\?[ \t]*local\.go_directive[ \t]*:[ \t]*"\$\{local\.go_directive\}\.0"[ \t]*$/m.test(server)) {
		errs.push(`${SERVER_TF} does not default a minor-only \`go\` directive to a .0 patch; \`go 1.28\` would render a URL that 404s.`);
	}
	const lm = /^[ \t]*go_directive[ \t]*=[ \t]*regex\("([^"]*)",[ \t]*file\("\$\{local\.app_dir\}\/go\.work"\)\)\[0\][ \t]*$/m.exec(server);
	if (!lm) {
		errs.push(`${SERVER_TF} has no \`go_directive = regex("…", file("\${local.app_dir}/go.work"))[0]\` local — the toolchain is being remembered again rather than read.`);
		return errs;
	}
	const t = toJsRegExp(lm[1]);
	if ("error" in t) {
		errs.push(`the go_directive pattern in ${SERVER_TF} ${t.error}`);
		return errs;
	}
	const m = t.re.exec(work);
	if (!m || m.length < 2 || m[1] === undefined) {
		errs.push(`the go_directive pattern ${JSON.stringify(lm[1])} captures nothing from go.work; the stack would not plan.`);
	} else if (m[1] !== want) {
		errs.push(`${SERVER_TF} extracts Go ${JSON.stringify(m[1])} from go.work, but go.work says ${JSON.stringify(want)}.`);
	}
	return errs;
}

/** Reads one required file, exiting non-zero when it is absent. */
function mustRead(path) {
	if (!existsSync(path)) {
		console.error(`✗ ${path} is missing — a check that measures nothing must fail, not pass.`);
		process.exit(1);
	}
	return readFileSync(path, "utf8");
}

/** Runs the check against this harness and the app checkout beside it. */
function main() {
	const app = process.env.ALETHIA_APP_DIR || join(HARNESS, "../app");
	const errs = check({
		work: mustRead(join(app, "go.work")),
		tmpl: mustRead(join(HARNESS, CLOUD_INIT)),
		server: mustRead(join(HARNESS, SERVER_TF)),
	});
	for (const e of errs) console.error(`✗ ${e}`);
	if (errs.length) process.exit(1);
	console.log(`✓ the sandbox box's Go toolchain is read from ${join(app, "go.work")}`);
}

/** Feeds each assertion a fixture that must fail it; the exit code is the test. */
function selfTest() {
	const work = "go 1.26.6\n\nuse (\n\t./apps/runner\n)\n";
	const tmpl = 'runcmd:\n  - [sh, -c, "curl -fsSL https://go.dev/dl/go${go_version}.linux-amd64.tar.gz -o /tmp/go.tgz"]\n';
	const server = [
		"locals {",
		'  app_dir      = var.app_dir != "" ? var.app_dir : "${path.module}/../../../app"',
		'  go_directive = regex("(?m)^go +([0-9]+[.][0-9]+(?:[.][0-9]+)?)", file("${local.app_dir}/go.work"))[0]',
		'  go_version = length(split(".", local.go_directive)) == 3 ? local.go_directive : "${local.go_directive}.0"',
		"}",
		"  user_data = templatefile(x, {",
		"    go_version = local.go_version",
		"  })",
	].join("\n");
	let fails = 0;
	/** Asserts one fixture's verdict. */
	const expect = (name, files, wantFail) => {
		const n = check({ work, tmpl, server, ...files }).length;
		if ((n > 0) !== wantFail) {
			console.error(`✗ ${name}: ${n} finding(s), wanted ${wantFail ? "some" : "none"}`);
			fails++;
		} else console.log(`✓ ${name}`);
	};
	expect("the real shape passes", {}, false);
	expect("a hardcoded tarball fails", { tmpl: tmpl.replace("${go_version}", "1.24.5") }, true);
	expect("two tarballs fail", { tmpl: tmpl + tmpl }, true);
	expect("no tarball fails", { tmpl: "runcmd: []\n" }, true);
	expect("an unsupplied go_version fails", { server: server.replace("    go_version = local.go_version\n", "") }, true);
	expect("no minor-only default fails", { server: server.replace(' : "${local.go_directive}.0"', " : local.go_directive") }, true);
	expect("the old ../../go.work path fails", { server: server.replace("${local.app_dir}/go.work", "${path.module}/../../go.work") }, true);
	expect("a backslash in the pattern fails", { server: server.replace("[0-9]+[.]", "\\d+\\.") }, true);
	expect("a pattern that captures a different version fails", { server: server.replace("(?:[.][0-9]+)?)", ")") }, true);
	expect("a pattern that matches nothing fails", { server: server.replace("^go +", "^toolchain +") }, true);
	expect("a minor-only go.work fails (no tarball)", { work: "go 1.26\n" }, true);
	expect("go.work with no directive fails", { work: "use ./x\n" }, true);
	if (fails) {
		console.error(`✗ box-go-toolchain self-test: ${fails} failure(s)`);
		process.exit(1);
	}
	console.log("✓ box-go-toolchain self-test passed");
}

if (process.argv[2] === "--self-test") selfTest();
else main();
