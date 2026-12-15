# Chart vulnerability gate refused platform 1.0.0-alpha.7 (2026-12-15)

PRIVATE. The app repo is public: none of this goes into an app PR, issue, commit or comment.

## What failed

- Run: `alethialabs-io/alethialabs` release-chart.yml run 49605013615 (workflow_run after Release
  platform, tag `v1.0.0-alpha.7`, sha 8873cb323507e5c6cf665f327c14313b213bd5bc).
- Step: "Vulnerability gate": `runner (ghcr.io/alethialabs-io/runner@sha256:38fef6263c9b8a3f923fe259d9ee27fcf34e9c51c1b2135be88182e96b9138ea): 11 HIGH and 0 CRITICAL findings with a fix available`.
- Scanner: Trivy 0.76.2, `--severity HIGH,CRITICAL`, linux/amd64, with the tag tree's
  `scripts/release/chart-trivy-ignore.yaml` (127 entries) applied. Artifact
  `chart-vulnerability-scan-49605013615`. Every other image had 0 fixable findings.
- Runner image OS: Alpine 3.25.0. **No OS-package findings**: all 11 are Go modules inside upstream
  binaries. None is in the Alethia-built `/usr/local/bin/runner`.

## The 11 findings

| # | Advisory | Module | Installed | Fixed in | Binary (Trivy target) |
|---|---|---|---|---|---|
| 1 | CVE-2026-116587 | github.com/go-jose/go-jose/v4 | v4.1.4 | 4.1.6 | `opt/alethia/engines/tofu/1.13.11/tofu` |
| 2 | CVE-2026-116591 | github.com/klauspost/compress | v1.19.2 | 1.20.2 | `opt/alethia/engines/tofu/1.13.11/tofu` |
| 3 | CVE-2026-56864 | golang.org/x/mod | v0.39.0 | 0.40.0 | `opt/alethia/engines/tofu/1.13.11/tofu` |
| 4 | CVE-2026-56865 | golang.org/x/mod | v0.39.0 | 0.40.0 | `opt/alethia/engines/tofu/1.13.11/tofu` |
| 5 | CVE-2026-78661 | golang.org/x/net | v0.57.0 | 0.62.0 | `opt/alethia/engines/tofu/1.13.11/tofu` |
| 6 | CVE-2026-78669 | golang.org/x/net | v0.57.0 | 0.60.0 | `opt/alethia/engines/tofu/1.13.11/tofu` |
| 7 | CVE-2026-84445 | google.golang.org/grpc | v1.83.1 | 1.83.2 | `opt/alethia/engines/tofu/1.13.11/tofu` |
| 8 | CVE-2026-116591 | github.com/klauspost/compress | v1.18.7 | 1.20.2 | plugin cache: `aliyun/alicloud/2.5.0` provider |
| 9 | CVE-2026-116591 | github.com/klauspost/compress | v1.18.0 | 1.20.2 | plugin cache: `hashicorp/helm/3.3.0` provider |
| 10 | CVE-2026-116591 | github.com/klauspost/compress | v1.19.2 | 1.20.2 | plugin cache: `siderolabs/talos/0.12.0` provider |
| 11 | CVE-2026-116591 | github.com/klauspost/compress | v1.20.1 | 1.20.2 | `usr/local/lib/alethia/cosign` (cosign 3.1.6) |

Sources in the app tree: OpenTofu and cosign are baked by `apps/runner/Dockerfile.base`
(`TOFU_VERSION=1.13.11`, `COSIGN_VERSION=3.1.6`); the providers come from `tofu init` of the project
templates' committed `.terraform.lock.hcl` in `apps/runner/Dockerfile`.

## Why the gate refused alpha.7 when alpha.6 passed

1. **Six of the seven OpenTofu findings were already reviewed**, but the entries named
   `usr/local/bin/tofu`. #9196 (IAC-P2e) moved the binary to `/opt/alethia/engines/tofu/<v>/tofu` and
   left `/usr/local/bin/tofu` as a symlink. Trivy reports the real file, so those entries matched
   nothing from alpha.7 on.
2. **CVE-2026-116591 is new** (klauspost/compress < 1.20.2). It was in no entry, and it hits the
   OpenTofu binary, three providers and cosign (cosign was added in #9092).

## Is there a version to bump to? (checked 2026-12-15 against the upstream go.mod files)

- OpenTofu: v1.13.11 is the newest release (also v1.12.13); the `v1.13` branch still pins the
  vulnerable versions. **No fix.**
- cosign: v3.1.6 is the newest v3 (v2.6.6 is older line); v3.1.6 has compress v1.20.1; `main` has
  v1.20.5 but is unreleased. **No fix.**
- terraform-provider-helm: v3.3.0 is the newest; `main` still has compress v1.18.0. **No fix.**
- terraform-provider-talos: v0.12.0 is the newest stable; v0.13.0-beta.1 has v1.20.5 (a beta, not
  taken). **No stable fix.**
- terraform-provider-alicloud: v2.6.0 (newest) still has compress v1.18.7. **No fix.**

So "rebuild with patched dependencies" is not possible today. The fix is reviewed, expiring entries
(precedent #9140).

## Fix (app PR #9397, branch feat/chart-gate-runner)

`scripts/release/chart-trivy-ignore.yaml`:
- the seven OpenTofu entries name `opt/alethia/engines/tofu/1.13.11/tofu` (version-pinned, so a new
  baked version is reviewed again);
- CVE-2026-116591 added to the providers group (`home/runner/.terraform.d/plugin-cache/**`) and in a new
  `runner-cosign` group (`usr/local/lib/alethia/cosign`);
- all expire 2027-03-01.

Verified offline: `trivy convert --ignorefile <file>` over the run's own `runner.json` gives 0
fixable findings with the new file and 11 with dev's file (control).

Reachability notes: the OpenTofu binary is the IaC engine, run on job input by the runner. cosign only
verifies OpenTofu release signatures at build time and at runtime engine download. The providers run
under OpenTofu. klauspost/compress is a decompression path. Re-review when any of the upstreams
above ships a release with the patched modules; the cheapest early exit is a cosign 3.1.7.

## Re-review triggers

- OpenTofu 1.13.12 / 1.14.x: bump `TOFU_VERSION` + pins in Dockerfile.base and `packages/core/compat/matrix.json`, and drop the runner-tofu group.
- cosign release with compress >= 1.20.2: bump `COSIGN_VERSION` + sha256 pins, and drop runner-cosign.
- Provider releases: template lock bumps.
