#!/usr/bin/env bash
# PreToolUse(Bash) guard: agents spend money only inside a budget the maintainer set.
#
# The maintainer delegated everything except two things: spend beyond a budget (this file) and
# irreversible deletion (.claude/hooks/guard-destroy.sh). The envelope is EUR 80 per ROLLING 7
# days, across every instance on this machine. It is a constant below, with NO env-var override:
# escape hatches are the maintainer's, and raising the budget is a reviewed PR.
#
# THE LEDGER: ~/.alethia/spend-ledger.jsonl — outside the repo, so it survives worktrees and
# every instance shares it. One JSON line per charge. `pnpm spend:status` prints the window.
#
# A charge is taken at PreToolUse, BEFORE the command runs, and is never refunded: not when the
# command fails (a failed `env:box` may still have created a server), and not when it NEVER RUNS
# at all — a sibling hook refused it, or the user declined the permission prompt. Over-counting is
# the conservative direction. A refusal exits 2 and names the action, its price, the rolling total
# and the budget.
#
# ONE CHARGE PER TOOL CALL, HOWEVER MANY COPIES OF THIS GUARD ARE REGISTERED. While the public
# repo's in-tree .claude/hooks/guard-spend.sh and the private harness's hooks/guard-spend.sh are
# BOTH registered (settings.json + settings.local.json), Claude Code runs both — in parallel — on
# the same payload, and before this rule every priced action was charged twice (two `env:box`
# runs read EUR 4, not 2). Each ledger line now carries the hook input's `tool_use_id`, and a
# charge whose tool_use_id is already in the ledger is NOT appended again (the check runs under
# the ledger lock, before the budget check, so the second copy neither double-charges nor refuses
# a call the first copy already admitted). That relies on the mkdir lock serialising the two copies,
# which it does on macOS; where it does not (measured on a Linux CI runner), both copies append
# and both fail the read-back — refused and over-charged, never under-charged. The id is the only
# dedupe key, deliberately: it is unique per tool call, so two GENUINE calls of the same command — parallel calls in one message,
# a retry after a declined prompt — have different ids and are each charged. A payload with no
# usable id (an older client, Codex, a malformed value) is NOT deduplicated, so the failure mode of
# this rule is a double charge, never a missing one. A command+session+time-window key was
# rejected because its failure mode is the opposite: it silently drops a real second call.
#
# THE LEDGER FAILS CLOSED FOR A CHARGE. A priced command is refused when the ledger directory
# cannot be written, the ledger exists but cannot be read or written, a line in it does not parse,
# the append fails (a full disk), or the appended charge does not read back. "charged" is printed
# only after the read-back. A command with no price never opens the ledger.
#
# CRASH DIRECTION IS FAIL-OPEN, deliberately: a crash (exit other than 0/2) is an allow, because no
# hook sets `onFailure: "block"` and a guard bug must never brick every Bash call. Every refusal
# here is an explicit exit 2. The one input it cannot work without is jq: with no jq the command
# cannot be read, so any payload that MENTIONS a priced or refused action is refused (R-NOJQ)
# rather than allowed blind.
#
# ── THE PRICE TABLE (cents; each line says where the number comes from) ─────────────────────────
#   C-BOX        100   `pnpm env:box` — PER BRING-UP, not per hour. A cpx42 sandbox at EUR 0.1114/h
#                      (infra/sandbox, CLAUDE.md §3); the env:timer LaunchAgent reaps it after 90 idle
#                      minutes, so one bring-up is a working session and EUR 1 buys ~9 box-hours. A
#                      box kept busy longer is under-charged and a no-op `env:box` on a live box is
#                      charged anyway; both are accepted for an estimate. Any spelling that runs
#                      the script counts: /abs/path/pnpm, npx pnpm, corepack pnpm. REFUSED outright
#                      when the reap LaunchAgent is not installed — without it a box bills
#                      EUR 69.49/month until a human notices.
#   C-NIGHTLY          `gh workflow run e2e-nightly.yml`, priced PER PROVIDER the run reaches.
#                      HETZNER (re-priced 2026-12-22 from list prices — see HETZNER LIST PRICES below):
#                      one cluster of the run's largest shape held for the provision job's whole
#                      timeout-minutes, + IPs, LBs, the bucket, a snapshot allowance, × 1.2:
#                        floor (no heavy input)            47    (68 with a rider: 350 min)
#                        dimension=templates               97    (144 with a rider)
#                        dimension=golden                  56    (81 with a rider; was 47, the floor)
#                        fabric_demo (always a rider)     198
#                        full_bar / maxconfig|addons|full 212    (319 with a rider)
#                      Several heavy inputs on one hetzner leg are ONE cluster, priced once. Was a flat
#                      50 floor + 1500 per heavy input (full bar 1550): the "EUR 10–20" managed-cloud
#                      midpoint, ~7x what the Hetzner list prices say the worst case can cost.
#                      CIVO (#10057; dispatch-only and FLOOR-only — the app workflow's gate refuses
#                      every other dimension before anything is built):
#                20    one g4s.kube.medium node (USD 20/month list) + its CCM load balancer
#                      (USD 10/month) held for up to 4 hours, × ~1.2, rounded up. The template's
#                      hand-run floor proof on 2026-12-27 cost ~USD 0.35 for three short clusters
#                      on the account's credit. The account's backstop is a personal card, so it is
#                      priced, not treated as credit. A heavy input on civo falls to the GCP/ALIBABA
#                      formula below: it buys nothing (the gate refuses it), and the guard must not
#                      price lower than a run it cannot see refused.
#                      GCP and ALIBABA (not yet re-priced; no credits yet):
#                50    the green floor,
#               +1500  for EACH heavy input, PER PROVIDER the run reaches: full_bar, fabric_demo,
#                      secrets_xacct, xacct_registry, cli_demo_grid, and dimension=
#                      maxconfig|addons|full (the input's own description: "heavy + costly"). A
#                      managed-cloud max-config apply (EKS/GKE/AKS + a managed DB + 18 add-ons) for
#                      a 3–6 h run is EUR 10–20; 15 is the midpoint. cli_demo_grid reaches FOUR
#                      providers (hetzner, aws, gcp, azure), everything else one.
#               +300   for keyless_db, which is NOT a max-config run: one floor-sized cluster plus
#                      one small IAM-auth database for about 80 minutes. MEASURED 2026-11-15 in Cost
#                      Explorer (RECORD_TYPE=Usage, before credits), account 270587882865: usage
#                      was USD 0.25-0.29/day on 2026-11-10..13 (one scheduled aws leg a day) and
#                      USD 0.55 on 2026-11-14, the day the keyless aws dispatch (run 43592824666,
#                      78 min provision job) ran on top: about USD 0.30 for the leg. 300 is ~10x
#                      that on purpose: Cost Explorer lags up to a day, and an orphaned EKS
#                      control plane or RDS instance bills until the reaper finds it.
#   C-AI          10   `gh workflow run e2e-ai-nightly.yml` — real-model tokens, cents per run.
#   C-BYOMYSQL   200   `gh workflow run byo-users-managed-mysql.yml` — one Aurora MySQL db.t4g.medium
#                      and one RDS MySQL db.t4g.micro for about an hour, created and deleted by the
#                      run (#6536). Under USD 0.10 in fact; priced high on purpose.
#   C-CREDIT       0   every action that spends only on a CREDIT-FUNDED cloud (CREDIT_FUNDED_PROVIDERS
#                      below: azure, aws): `gh workflow run e2e-nightly.yml -f provider=aws|azure`
#                      whatever its other inputs; the credit-funded legs of a multi-provider run
#                      (cli_demo_grid reaches hetzner, aws, gcp and azure: aws and azure are free, the
#                      run is priced on hetzner and gcp only); oneclick-aws.yml, oneclick-azure.yml and
#                      selfhost-stack-proof.yml (its `clouds` input offers only aws, azure or both),
#                      runner-template-proof.yml (the e2e AWS account only, app #9726), by
#                      dispatch, raw `gh api` dispatch or rerun, with no C-UNKNOWN surcharge (no input
#                      can move them off those clouds); and a rerun of an e2e-nightly Provision job
#                      whose name ends in (aws) or (azure). Maintainer rulings 2026-12-12 and
#                      2026-12-20: Azure and AWS each hold more than USD 1k of credits, so they have NO
#                      weekly budget. Still charged at 0 so the ledger shows every such run. Only an
#                      EXPLICIT `provider=` input counts: the input's default is hetzner.
#   C-DRILL      100   `gh workflow run restore-drill.yml` — one spot instance in the alethia-backup AWS
#                      account for about an hour (60 GB gp3, one public IPv4), terminated by the run
#                      and by its own maximum lifetime (infra/backup-account/README.md "Cost": under
#                      USD 1 a run). Priced at the conservative EUR 1.
#   C-SELFHOST    81   `gh workflow run selfhost-nightly.yml` — the self-host L3 install on Hetzner: two
#                      disposable VMs (cx33, EUR 0.0136/h; cpx32 fallback, EUR 0.0569/h, priced as the
#                      fallback) for each job's whole timeout (180 and 90 min), plus the install job's
#                      cluster round trip, at list prices (selfhost_cents below). Was a flat 100.
#   C-BROWSER-AGENT 700 × runs   `gh workflow run browser-agent-acceptance.yml` (app #9619): an agent drives
#                      sign-up → receipt in Chromium `runs` times (input, default 3 → 2100). About EUR 7 a
#                      run, mostly Anthropic API tokens (capped per run by its max_usd_per_run input), plus
#                      a few cents of Hetzner that are NOT attributed to the Hetzner sub-budget. A runs
#                      value outside 1–99 (0, non-numeric, unreadable) is priced at the default 3. A
#                      rerun is C-RERUN 2100 (the run object carries no inputs); a raw `gh api` dispatch
#                      2100 + C-UNKNOWN 100.
#   C-LOCALE2E  1500   scripts/e2e/{provisioning,keyless-db,registry,secrets}-e2e.sh run locally:
#                      the same real-cloud applies as one heavy nightly leg. When the command names
#                      hetzner: 319, the hetzner heavy shape at the rider bound, attributed to Hetzner.
#   C-HCLOUD           `hcloud --context alethia-e2e|alethia-sandbox <resource> create`, at list prices:
#                      server = (its --type + an IPv4) × 24 h × 1.2 (cx23 28, cpx22 93, cpx32 167);
#                      load-balancer = (lb11|lb21|lb31 + IPv4) × 24 h × 1.2 (lb11 35); volume = a whole
#                      month of its --size × EUR 0.0572/GB × 1.2 (10 GB 69); primary-ip 60, floating-ip
#                      360 (a month). METADATA is FREE (0, re-priced 2026-12-22): ssh-key, firewall,
#                      network, placement-group, certificate, zone create — and every non-create verb
#                      (label, add-rule, attach, …) as before. A server of an unknown or unreadable
#                      type, or any other resource's create, keeps the old flat 100.
#   C-UNKNOWN    100   a dispatch the guard cannot price from its inputs — a workflow not in the
#                      table below, a numeric workflow id, `gh workflow run` naming no workflow it can
#                      read, or a raw `gh api …/workflows/<f>/dispatches` of a priced or unknown
#                      workflow; also a rerun of a workflow not in the table. A conservative default,
#                      not a measurement. For a PRICED workflow whose inputs it cannot read (`--json`
#                      on stdin, a raw `gh api` dispatch) it is charged ON TOP of that workflow's
#                      no-input price, so the charge never falls below the known floor.
#   C-CLOUDCREATE 500  each expensive cloud CREATE, priced per command: aws ec2 run-instances|
#                      create-nat-gateway, eks create-cluster|create-nodegroup, rds create-db-instance|
#                      create-db-cluster, elasticache create-*, opensearch create-domain; gcloud
#                      [alpha|beta] container clusters create, compute instances create, sql instances
#                      create; az aks create, vm create, postgres|mysql flexible-server create, redis
#                      create; aliyun cs|ecs|rds Create*/create-* and ecs RunInstances|run-instances. An
#                      estimate of a day of a managed cluster/database/NAT left running; every other
#                      cloud command (reads AND other writes) is free. The aws and az creates are
#                      C-CREDIT at 0 since 2026-12-20 (AWS and Azure credits); gcloud and aliyun stay
#                      at 500.
#   C-RERUN            `gh run rerun <id>` — the run's workflow is looked up over the REST API and
#                      priced from the same table: free → 0, prod → 0, e2e-ai → 10,
#                      byo-users-managed-mysql → 200, restore-drill → 100, selfhost-nightly → 100,
#                      oneclick-aws|oneclick-azure|selfhost-stack-proof → 0 (C-CREDIT), not in the
#                      table → 100 (C-UNKNOWN). An
#                      e2e-nightly rerun is charged per "Provision" job it runs again (all of them;
#                      only the failed ones with --failed; the one named with --job): 50 for a
#                      SCHEDULED run (the floor is the only scheduled dimension) and 1550 for a
#                      dispatched one, because a run object carries no inputs and a dispatch may
#                      have been heavy — on HETZNER 68 (floor at the rider bound: a standing variable
#                      can add a rider) and 319 (heavy at the rider bound). The job's provider is read from its name's trailing
#                      "(<provider>)": an aws or azure job is C-CREDIT, a name with none is taken as
#                      hetzner (the default provider). A rerun with no run id, or whose lookup fails,
#                      is refused (R-RERUN).
#
# ── THE HETZNER SUB-BUDGET (maintainer rulings 2026-12-20 and 2026-12-31) ──────────────────────
# Hetzner is real money, so it has its own cap INSIDE the EUR 80 envelope: HETZNER_WEEKLY_CAP_CENTS
# (EUR 40 since the maintainer's ruling of 2026-12-31; it was EUR 18 from 2026-12-20) per rolling
# 7 days, summed over ledger lines attributed to Hetzner. A
# charge that would take that sum over the cap is refused (R-HETZNER), whatever the EUR 80 total.
# Attributed to Hetzner: env:box (C-BOX), a disposable hcloud create (C-HCLOUD), selfhost-nightly
# (C-SELFHOST, two hcloud VMs), an e2e-nightly with provider hetzner or no provider (C-NIGHTLY) and
# the hetzner leg of a cli_demo_grid, and the hetzner Provision jobs of a nightly rerun. A Hetzner
# full bar is priced 212 (2026-12-22, list prices; it was 1550), so eighteen fit in a week. New ledger lines carry a "provider" field (empty
# when the charge is not attributed to one cloud); a line without the field (written before
# 2026-12-20) is attributed from its rule: C-BOX, C-HCLOUD, C-SELFHOST and C-NIGHTLY count as
# Hetzner (the nightly's provider was not recorded, and hetzner is its default), as does a C-RERUN
# of e2e-nightly or selfhost-nightly. Over-attributing is the conservative direction.
#
# ── ALWAYS REFUSED ──────────────────────────────────────────────────────────────────────────────
# The maintainer's ruling (2026-11-22): the ONLY spend refusal is the budget itself (and, since
# 2026-12-20, its Hetzner sub-budget), plus the rules
# that keep the budget and its reaper honest, plus wrong-account protection. Anything else an
# instructed agent does is priced (above) or free (below), never refused.
#   R-BUDGET     a charge that would take the rolling 7-day total over the budget.
#   R-HETZNER    a charge that would take the rolling 7-day Hetzner sum over HETZNER_WEEKLY_CAP_CENTS.
#   R-LEDGER     writing, moving or deleting the ledger (that would reset the budget), or a ledger
#                that cannot be read, written, appended to or read back while charging.
#   R-REAP       anything that stops the box being reaped: `env:box` without the LaunchAgent,
#                `pnpm env:timer off`, touching ALETHIA_REAP_AFTER_MIN, or unloading/editing
#                ~/Library/LaunchAgents/io.alethialabs.sandbox-reap.plist.
#   R-RERUN      a rerun the guard cannot look up to price: no literal run id, a non-numeric job
#                id, a failed or empty run/job lookup.
#   R-NOJQ       no jq, and the payload mentions a priced or refused action (see above).
#   R-NIGHTLY    e2e-nightly with alibaba_allow_prepaid (~USD 150/month, non-refundable) or
#                azure_redis_allow_known_bad (a measured capacity failure, orphan risk).
#   R-HCLOUD     any hcloud mutation without an explicit disposable --context (the default
#                context on this Mac is ANOTHER COMPANY's production — wrong-account protection,
#                not spend), or with HCLOUD_TOKEN set.
#
# FREE AND ALLOWED: every workflow classed `free` or `prod` in the table — production deploy,
# release and infra workflows dispatch and rerun at no charge, because production ships through
# them when the maintainer instructs it (guard-merge.sh still governs promotion merges) — gh run
# cancel, `gh variable set|delete` of any variable, every aws/gcloud/az/aliyun command other than
# the C-CLOUDCREATE creates (s3 writes, IAM, resizes, deletes included), the stripe CLI including
# --live, vercel including --prod/promote/rollback, pnpm env:up|push|logs|status|down|reap, every
# read. A literal live Stripe key in a command is guard-secrets.sh's concern, not this file's.
#
# gh's global flags before the subcommand are parsed by lib/cmdline.sh, so a command spelled that
# way is priced like any other.
#
# BOUNDARIES — deliberately NOT caught here:
#   · spend inside a script file, an alias, or text built at run time (`eval`).
#   · Write/Edit tool calls on the plist or the ledger (this hook sees Bash only).
#   · cloud consoles, the Stripe/Vercel MCP tools, anything that is not a Bash command.
#   · the price is an ESTIMATE taken before the run; the ledger is not reconciled with invoices.
#   · a cloud create NOT in the C-CLOUDCREATE list (a load balancer, a GPU node via an IaC tool,
#     terraform/tofu, a CloudFormation stack, kubectl scaling a node group) is free here.
#   · heavy e2e-nightly inputs passed through `--json` or a raw `gh api` dispatch are unread: the
#     charge is the floor + C-UNKNOWN, not the heavy price, and R-NIGHTLY cannot see them.

SPEND_BUDGET_EUR_7D=80
SPEND_WINDOW_SEC=604800
# Clouds whose runs draw on credits, not money (C-CREDIT, rulings 2026-12-12 and 2026-12-20: Azure
# and AWS each hold more than USD 1k, so they have no weekly budget). Removing one puts its runs
# back on the EUR budget.
CREDIT_FUNDED_PROVIDERS="azure aws"
# The Hetzner sub-budget: EUR 40 a rolling week (maintainer ruling 2026-12-31, by form, raising the
# EUR 18 of the 2026-12-20 ruling so real-data page looks and high-availability proof runs fit).
# Cents per rolling 7 days, inside the EUR 80 envelope, which is unchanged. A constant, like the budget: raising it is a reviewed PR.
HETZNER_WEEKLY_CAP_CENTS=4000

is_credit() { case " $CREDIT_FUNDED_PROVIDERS " in *" $1 "*) [ -n "$1" ] ;; *) return 1 ;; esac; }

# ── HETZNER LIST PRICES (re-priced 2026-12-22 from real prices; founder ruling 2026-12-22) ─────
# Hetzner bills by the hour a resource EXISTS, so a Hetzner leg is priced from what it can buy and
# for how long it can hold it: (servers × their hourly price + their Primary IPv4s + load balancers
# + one Object Storage base) × the workflow job's timeout-minutes, + a snapshot allowance, × a 20%
# margin, rounded UP to the cent. The timeout is the job's hard bound — the run's own teardown and
# e2e-orphan-reaper.yml remove what a cancelled job leaves; the margin covers that overrun.
#
# Units: 1/10000 EUR (e4) per hour, EUR excl. VAT, the cheapest-to-dearest EU location's DEAREST
# figure (fsn1/nbg1; hel1 is cheaper).
# SOURCES, read 2026-12-18 from the Hetzner Cloud API (GET /v1/server_types, /v1/load_balancer_types,
# /v1/pricing) and recorded in the app's packages/core/hcloudcost/prices.go (PricesAsOf 2026-12-18),
# cross-checked against https://www.hetzner.com/cloud/regular-performance/ and
# https://www.hetzner.com/cloud/load-balancer ; Object Storage read 2026-12-22 from
# https://www.hetzner.com/storage/object-storage/ (EUR 6.49/month cap, EUR 0.0104/h, billed for each
# hour at least one bucket exists).
HZ_PRICES_ASOF="2026-12-18 (Object Storage 2026-12-22)"
HZ_E4_IPV4=8      # Primary IPv4, EUR 0.0008/h (EUR 0.50/month); a Primary IPv6 is free
HZ_E4_LB11=112    # lb11, EUR 0.0112/h, plus its own IPv4
HZ_E4_OBJSTORE=104 # Object Storage base, EUR 0.0104/h (the e2e's bucket; usage is inside the 1 TB)
HZ_E4_VOL100=79   # 100 GB of block storage for add-on PVCs: 100 × EUR 0.0572/month ÷ 730 h
HZ_E4_SNAPSHOT=500 # flat EUR 0.05 a run for the Talos image snapshot (a ~1–2 GB image for hours costs
#                   cents; the image price per GB-month is not in prices.go, so this is an allowance)
HZ_MARGIN_PCT=120
# The e2e-nightly `provision` job's timeout-minutes (app .github/workflows/e2e-nightly.yml): 350 when a
# rider (fabric_demo, keyless_db, secrets_xacct, xacct_registry) is on, else 230.
HZ_NIGHTLY_MIN=230
HZ_NIGHTLY_RIDER_MIN=350
# One civo floor leg (#10057), in cents: a g4s.kube.medium node (USD 20/month ≈ 0.0274/h) and the
# cloud controller's load balancer (USD 10/month ≈ 0.0137/h) held for the whole 230-min provision
# timeout, × 1.2: 0.041 × 3.83 h × 1.2 ≈ USD 0.19. Civo list prices, https://www.civo.com/pricing,
# read 2026-12-27. Rounded up to 20.
C_CIVO_NIGHTLY_CENTS=20

# hz_type_e4 <server type> — the hourly price of a Hetzner server type in e4 (dearest EU location),
# or nothing for a type not in the table (the caller then falls back to a conservative flat price).
hz_type_e4() {
	case "$1" in
	cpx11 | cx23) echo 88 ;;
	cax11) echo 96 ;;
	cx33) echo 136 ;;
	cpx21) echo 152 ;;
	cax21) echo 168 ;;
	cpx12) echo 184 ;;
	cx43) echo 256 ;;
	cpx31) echo 280 ;;
	cpx22) echo 312 ;;
	cax31) echo 336 ;;
	cx53) echo 473 ;;
	cpx41) echo 521 ;;
	cpx32) echo 569 ;;
	cax41) echo 657 ;;
	ccx13) echo 689 ;;
	cpx42) echo 1114 ;;
	cpx51) echo 1138 ;;
	ccx23) echo 1378 ;;
	cpx52) echo 1610 ;;
	cpx62) echo 2083 ;;
	ccx33) echo 2219 ;;
	ccx43) echo 4423 ;;
	ccx53) echo 8550 ;;
	ccx63) echo 13678 ;;
	esac
}

# hz_cents <servers> <server e4/h> <minutes> <load balancers> <volume e4/h> — sets HZ_CENTS: one
# Hetzner cluster held for <minutes>. Each server gets a Primary IPv4, plus one spare (the template's
# third hcloud_primary_ip); each LB an lb11 and its IPv4; one Object Storage base; the snapshot
# allowance; × HZ_MARGIN_PCT; rounded up to the cent.
hz_cents() {
	local n="$1" t="$2" min="$3" lbs="$4" vol="$5" hourly total
	hourly=$((n * t + (n + 1) * HZ_E4_IPV4 + lbs * (HZ_E4_LB11 + HZ_E4_IPV4) + HZ_E4_OBJSTORE + vol))
	total=$((hourly * min / 60 + HZ_E4_SNAPSHOT))
	# @mut-sub hz-margin s/HZ_MARGIN_PCT \+ 9999/100 + 9999/
	HZ_CENTS=$(((total * HZ_MARGIN_PCT + 9999) / 10000))
}

# C-SELFHOST: selfhost-nightly.yml (app) runs two jobs on Hetzner. `install` (timeout-minutes 180): one
# VM (scripts/ci/selfhost-hcloud-vm.sh tries cx33 then cpx32 — priced as cpx32, the dearer) plus the
# cluster round trip (scripts/ci/selfhost-cluster.sh: the template's control plane + up to 2 cpx22
# workers, 1 LB, the bucket) for the whole job; `upgrade` (timeout-minutes 90): one cpx32 VM. Was a
# flat 100 (the editions spec's EUR 1.00); from list prices it is 81.
selfhost_cents() {
	local vm=$((569 + HZ_E4_IPV4)) cl total
	cl=$((3 * 312 + 4 * HZ_E4_IPV4 + HZ_E4_LB11 + HZ_E4_IPV4 + HZ_E4_OBJSTORE))
	total=$(((vm + cl) * 180 / 60 + vm * 90 / 60 + HZ_E4_SNAPSHOT))
	C_SELFHOST_CENTS=$(((total * HZ_MARGIN_PCT + 9999) / 10000))
}
selfhost_cents

# hz_nightly_cents <shape> <rider 0|1> — sets HZ_CENTS for one hetzner Provision job of e2e-nightly.
#   floor      1 control plane + 1 worker, cpx22 (infra/templates/project/hetzner/variables.tf), 1 LB
#   templates  2 × cpx32 + a cpx32 control plane (test/e2e/fixtures/cluster_json.templates.hetzner.json), 1 LB
#   golden     the floor's servers (e2e-nightly.yml gives `golden` no cluster_json of its own, so it
#              builds the template shape: 1 control plane + 1 worker, cpx22), 2 LBs (the API's and the
#              ingress LB behind https://web.<domain>), 100 GB volumes (the golden app's in-cluster
#              Postgres, Redis and registry PVCs). Its bucket is the Object Storage base every leg
#              already carries; its DNS zone is hcloud metadata (free, as under C-HCLOUD). `golden`
#              is not a rider, so 230 min (350 when a rider input or standing variable is on) — the
#              job's timeout bound, not the ~60–90 min the run is expected to take.
#              230 min: (2×312 + 3×8 IPv4 + 2×(112+8) LB + 104 bucket + 79 volumes) = 1071 e4/h;
#              1071 × 230/60 = 4105 + 500 snapshot = 4605 e4; × 1.2 = 5526 → 56 cents.
#              350 min: 1071 × 350/60 = 6247 + 500 = 6747 e4; × 1.2 = 8096.4 → 81 cents.
#              (apps alethialabs PR #10779; the floor it fell back to before was 47 / 68.)
#   demo       3 × cpx32 + a cpx32 control plane (cluster_json.demo.hetzner.json), 2 LBs, 100 GB volumes
#   heavy      6 × cpx32 + a cpx32 control plane (cluster_json.heavy.hetzner.json; maxconfig.go sizes the
#              control plane to the worker type), 2 LBs, 100 GB volumes
# One job builds ONE cluster, so several heavy inputs on one hetzner leg take the largest shape, once.
hz_nightly_cents() {
	local min=$HZ_NIGHTLY_MIN
	[ "$2" = 1 ] && min=$HZ_NIGHTLY_RIDER_MIN
	case "$1" in
	heavy) hz_cents 7 569 "$min" 2 "$HZ_E4_VOL100" ;;
	demo) hz_cents 4 569 "$min" 2 "$HZ_E4_VOL100" ;;
	templates) hz_cents 3 569 "$min" 1 0 ;;
	golden) hz_cents 2 312 "$min" 2 "$HZ_E4_VOL100" ;;
	*) hz_cents 2 312 "$min" 1 0 ;;
	esac
}

_self="${BASH_SOURCE[0]}"
case "$_self" in */*) HOOK_DIR="${_self%/*}" ;; *) HOOK_DIR="." ;; esac
# shellcheck source=lib/cmdline.sh
. "$HOOK_DIR/lib/cmdline.sh"

LEDGER_DIR="$HOME/.alethia"
LEDGER="$LEDGER_DIR/spend-ledger.jsonl"
REAP_PLIST="$HOME/Library/LaunchAgents/io.alethialabs.sandbox-reap.plist"

# ── the workflow table ──────────────────────────────────────────────────────────────────────────
# EVERY workflow in .github/workflows must be classified here — a dispatch can only start a
# workflow_dispatch one, but `gh run rerun` can re-run any of them. --self-test checks both
# directions (an unclassified workflow, and an entry naming no file).
#   free     costs nothing worth metering (CI minutes on the repo's own runners)
#            (spend-report.yml: read-only cost APIs — 4 Cost Explorer requests per AWS account, two accounts, at USD 0.01 each — and one email)
#            (backup-status.yml: a few S3 GETs of small JSON pointers in the backup account, inside the free tier)
#            (stripe-setup.yml: Stripe TEST-mode API calls only — test mode bills nothing; a live key is refused)
#            (agent-evals.yml: a GitHub-hosted runner and a Postgres service container; no cloud, no model, no secrets)
#            (actions-cache-prune.yml: deletes this repo's own Actions cache entries over the REST API; no cloud)
#            (e2e-sso.yml: the console and a Keycloak container on a GitHub-hosted runner; no cloud, no secrets)
#   prod     ships or changes production — free (0); kept as its own class so the table still says
#            which workflows touch production
#   nightly  priced from its inputs (C-NIGHTLY)
#   ai       C-AI
#   byomysql C-BYOMYSQL
#   drill    C-DRILL
#   selfhost C-SELFHOST
#   credit   C-CREDIT — runs only on a credit-funded cloud (aws/azure), whatever its inputs
#   browseragent C-BROWSER-AGENT
#
# The table matches a workflow by FILE NAME, so it also prices a dispatch or rerun of the same file
# in alethialabs-io/ops (`gh workflow run restore-drill.yml --repo alethialabs-io/ops`). These moved
# there in #7970 and no longer exist in the app; --self-test accepts them as absent, and fails if one
# comes back there while still listed (then drop it from this list).
#
# Since 2026-12-22 the list also carries the workflows of the OTHER alethialabs-io repos that a
# session dispatches by hand, so none of them falls to C-UNKNOWN (EUR 1) for a run that buys no
# cloud resource (standing approval: a no-cloud workflow is class free):
#   ops      prod-readonly-query.yml (one reviewed SELECT over SSH to the existing prod box, 15 min on
#            a GitHub-hosted runner), stripe-webhook-health.yml (Stripe API reads), deploy-dry-run.yml
#            (assembles and compares, changes nothing), box-sshd-hardening.yml and deploy.yml (prod:
#            they change the existing prod box, buy nothing)
#   hosted   overlay-image.yml (an image build on a GitHub-hosted runner)
#   books    daily.yml, close.yml (Secrets Manager + a few S3 objects: inside the free tier)
OPS_REPO_WORKFLOWS="backup-status.yml restore-drill.yml spend-report.yml prod-readonly-query.yml stripe-webhook-health.yml deploy-dry-run.yml box-sshd-hardening.yml deploy.yml overlay-image.yml daily.yml close.yml"
# Workflows CLASSED BEFORE THEY EXIST in the app: the spec puts the price row ahead of the workflow
# (H10-0c before H10b and H11), so the first dispatch is never an unpriced one. image-hygiene.yml
# (class free: a report-only image scan on a GitHub-hosted runner, no cloud, no secrets) lands with
# app #9039, which classes it in-tree. The one-click workflows, e2e-sso.yml and release-chart.yml
# have landed on the app's dev and are no longer listed here.
# --self-test accepts each as absent OR present; once a file has landed, its entry here is inert and
# may be dropped.
# platform-kind.yml (class free: kind on a GitHub-hosted runner, no cloud, no secrets) lands with app #9830.
# e2e-proof-pr.yml (class free: reads a finished nightly's artifacts and opens a PR, no cloud) lands with app #10054.
PLANNED_WORKFLOWS="selfhost-stack-proof.yml image-hygiene.yml browser-agent-acceptance.yml runner-template-proof.yml platform-kind.yml e2e-proof-pr.yml"
wf_class() {
	case "$1" in
	ci.yml | exercise-cli-nightly.yml | exercise-plan-sweep.yml | exercise-mcp-nightly.yml | exercise-state-nightly.yml | release-gate.yml | release-gate-label.yml | codeql.yml | validate-runner.yml | workflow-health.yml | \
		merge-signal-health.yml | addon-render-determinism.yml | catalog-drift.yml | compat-drift.yml | \
		posthog-error-issues.yml | gate-fixme-currency.yml | template-proof-currency.yml | programme.yml | e2e-proof-pr.yml | \
		go-floors-rerecord.yml | e2e-issuer-health.yml | e2e-orphan-reaper.yml | hcloud-zone-probe.yml | hcloud-image-cache-prune.yml | \
		branch-flow-guard.yml | cla.yml | close-on-dev-merge.yml | byo-admission-kind.yml | \
		spend-report.yml | dependabot-overrides-sync.yml | backup-status.yml | stripe-setup.yml | version-packages.yml | \
		ui-conformance-scoreboard.yml | agent-evals.yml | restore-drill-selftest.yml | actions-cache-prune.yml | \
		selfhost-static.yml | selfhost-compose.yml | selfhost-release.yml | selfhost-helm.yml | \
		e2e-sso.yml | oneclick-static.yml | image-hygiene.yml | programme-live.yml | capture-plan-fixtures.yml | \
		prod-readonly-query.yml | stripe-webhook-health.yml | deploy-dry-run.yml | overlay-image.yml | daily.yml | close.yml | \
		platform-kind.yml)
		echo free
		;;
	deploy-*.yml | release-cli.yml | release-runner.yml | release-platform.yml | release-chart.yml | release-please.yml | publish-cli-release-metadata.yml | \
		mirror-cli.yml | mirror-skills.yml | infra-*.yml | promote.yml | backup-box-setup.yml | release-packages.yml | \
		publish-mcp-registry.yml | deploy.yml | box-sshd-hardening.yml)
		echo prod
		;;
	e2e-nightly.yml) echo nightly ;;
	e2e-ai-nightly.yml) echo ai ;;
	browser-agent-acceptance.yml) echo browseragent ;;
	byo-users-managed-mysql.yml) echo byomysql ;;
	restore-drill.yml) echo drill ;;
	selfhost-nightly.yml) echo selfhost ;;
	# The one-click templates and the direct-mode stack proof apply on AWS and Azure only.
	# @mut-sub credit-oneclick s/echo credit/echo selfhost/
	oneclick-aws.yml | oneclick-azure.yml | selfhost-stack-proof.yml | runner-template-proof.yml) echo credit ;;
	*) echo unknown ;;
	esac
}

# ── money ──────────────────────────────────────────────────────────────────────────────────────
eur() { printf '%d.%02d' $(($1 / 100)) $(($1 % 100)); }

now_epoch() {
	NOW="$(date +%s)"
}

# window_cents — sets WINDOW_CENTS: the sum of every charge in the last 7 days, and HETZNER_CENTS:
# the part of it attributed to Hetzner (see THE HETZNER SUB-BUDGET above). FAILS (1) when the
# ledger exists and cannot be read, or holds a line that does not parse — the caller refuses then:
# reading an unreadable ledger as "empty" is how a budget stops being enforced without a sign.
window_cents() {
	local out
	WINDOW_CENTS=0
	HETZNER_CENTS=0
	[ -e "$LEDGER" ] || return 0
	[ -r "$LEDGER" ] || return 1
	out="$(awk -v since=$((NOW - SPEND_WINDOW_SEC)) '
		/^[[:space:]]*$/ { next }
		!/"ts":[0-9]+/ || !/"cents":-?[0-9]+/ { bad++; next }
		{
			ts = $0; sub(/.*"ts":/, "", ts); sub(/[^0-9].*/, "", ts)
			# signed: a C-REPRICE reconciliation line carries a negative delta (see REPRICING)
			c = $0; sub(/.*"cents":/, "", c); sub(/[^-0-9].*/, "", c)
			if (ts + 0 < since) next
			s += c
			if ($0 ~ /"rule":"C-REPRICE"/) rp += c; else bk += c
			if ($0 ~ /"provider":"/) {
				p = $0; sub(/.*"provider":"/, "", p); sub(/".*/, "", p)
			} else {
				# A line from before the provider field: attribute it from its rule and action.
				r = $0; sub(/.*"rule":"/, "", r); sub(/".*/, "", r)
				if ($0 !~ /"rule":"/) r = ""
				p = ""
				# @mut-sub hetzner-legacy s/"hetzner"/""/
				if (r ~ /^C-(BOX|HCLOUD|SELFHOST|NIGHTLY)$/) p = "hetzner"
				if (r == "C-RERUN" && $0 ~ /(e2e|selfhost)-nightly/) p = "hetzner"
			}
			if (p == "hetzner") h += c
		}
		END { if (bad) exit 3; if (s < 0) s = 0; if (h < 0) h = 0; print s + 0, h + 0, bk + 0, rp + 0 }' "$LEDGER" 2>/dev/null)" || return 1
	read -r WINDOW_CENTS HETZNER_CENTS BOOKED_CENTS REPRICED_DELTA <<<"$out"
	case "$WINDOW_CENTS$HETZNER_CENTS$BOOKED_CENTS" in '' | *[!0-9]*) return 1 ;; esac
	case "$REPRICED_DELTA" in '' | *[!-0-9]*) return 1 ;; esac
	return 0
}

refuse() { # <rule-id> <what> [why]
	{
		echo "BLOCKED (guard-spend ${1}): ${2}"
		if [ -n "${3:-}" ]; then
			echo ""
			echo "  ${3}"
		fi
		echo ""
		echo "  Spend outside the EUR ${SPEND_BUDGET_EUR_7D}/7-day envelope is the maintainer's: ask the maintainer."
		echo "  Ledger: pnpm spend:status"
	} >&2
	exit 2
}

CHARGES=()
charge() { # <rule-id> <cents> <provider ("" = not one cloud's)> <label>
	CHARGES+=("$1|$2|$3|$4")
}
# split_charge <entry> — sets CH_ID, CH_CENTS, CH_PROV, CH_LABEL (the label may itself hold a `|`).
split_charge() {
	local r="$1"
	CH_ID="${r%%|*}"
	r="${r#*|}"
	CH_CENTS="${r%%|*}"
	r="${r#*|}"
	CH_PROV="${r%%|*}"
	CH_LABEL="${r#*|}"
}

json_str() { # escape for a JSON string, no fork
	local s="$1"
	s="${s//\\/\\\\}"
	s="${s//\"/\\\"}"
	s="${s//$'\n'/ }"
	s="${s//$'\t'/ }"
	s="${s//$'\r'/ }"
	printf '%s' "${s:0:240}"
}

# tool_use_id — sets TOOL_USE_ID from the hook payload, or empty when there is none usable. Only
# [A-Za-z0-9_-], at most 128 characters: anything else is treated as ABSENT, which charges (a
# double charge at worst), never as a key that could match a line it should not.
TOOL_USE_ID=""
PAYLOAD=""
tool_use_id() {
	local v
	v="$(jq -r '.tool_use_id // "" | strings' <<<"$PAYLOAD" 2>/dev/null)" || v=""
	case "$v" in '' | *[!A-Za-z0-9_-]*) v="" ;; esac
	[ ${#v} -le 128 ] || v=""
	TOOL_USE_ID="$v"
}

settle() {
	[ ${#CHARGES[@]} -gt 0 ] || return 0
	tool_use_id
	local c total=0 htotal=0 desc=""
	for c in "${CHARGES[@]}"; do
		split_charge "$c"
		total=$((total + CH_CENTS))
		[ "$CH_PROV" = hetzner ] && htotal=$((htotal + CH_CENTS))
	done
	mkdir -p "$LEDGER_DIR" 2>/dev/null
	if ! [ -d "$LEDGER_DIR" ] || ! [ -w "$LEDGER_DIR" ]; then
		# @mut ledger-dir
		refuse R-LEDGER "the spend ledger directory $LEDGER_DIR cannot be created or written, so this charge cannot be recorded. Nothing was run." \
			"Fix the directory (permissions, a full disk) and run the command again."
	fi
	# Serialise the check-and-append across instances. A lock older than 60 s is a crashed hook.
	local lock="$LEDGER_DIR/spend-ledger.lock" tries=0
	while ! mkdir "$lock" 2>/dev/null; do
		tries=$((tries + 1))
		if [ "$tries" -gt 50 ]; then
			if [ -n "$(find "$lock" -maxdepth 0 -mmin +1 2>/dev/null)" ]; then
				rmdir "$lock" 2>/dev/null
				continue
			fi
			refuse R-BUDGET "the spend ledger is locked by another instance; nothing was charged or run." "Try again in a moment."
		fi
		sleep 0.1
	done
	now_epoch
	if [ -e "$LEDGER" ] && ! [ -w "$LEDGER" ]; then
		rmdir "$lock" 2>/dev/null
		# @mut ledger-unwritable
		refuse R-LEDGER "the spend ledger $LEDGER cannot be written, so this charge cannot be recorded. Nothing was run."
	fi
	if ! window_cents; then
		rmdir "$lock" 2>/dev/null
		# @mut ledger-unreadable
		refuse R-LEDGER "the spend ledger $LEDGER cannot be read or holds a line that does not parse, so the 7-day total is unknown. Nothing was run." \
			"Inspect it with pnpm spend:status; a ledger that cannot be read must not count as an empty one."
	fi
	# The other registered copy of this guard already charged THIS tool call: record nothing, and
	# do not re-run the budget check against a total that already includes this charge.
	if [ -n "$TOOL_USE_ID" ] && [ -f "$LEDGER" ] && grep -qF "\"tool_use\":\"$TOOL_USE_ID\"}" "$LEDGER" 2>/dev/null; then
		rmdir "$lock" 2>/dev/null
		# The other copy may be the app's OLDER in-tree guard, which knows no Hetzner cap. Its line is
		# already in HETZNER_CENTS (attributed from its rule), so a Hetzner charge that leaves the sum
		# over the cap is refused here, whichever copy appended.
		if [ "$htotal" -gt 0 ] && [ "$HETZNER_CENTS" -gt "$HETZNER_WEEKLY_CAP_CENTS" ]; then
			# @mut dedupe-hetzner
			refuse R-HETZNER "this command spends EUR $(eur "$htotal") on Hetzner, and the rolling 7-day Hetzner total including it is EUR $(eur "$HETZNER_CENTS"), over the cap of EUR $(eur "$HETZNER_WEEKLY_CAP_CENTS") (maintainer ruling 2026-12-20)." \
				"Another registered copy of this guard already recorded the charge. AWS and Azure run on credits with no weekly cap: prove it there."
		fi
		echo "guard-spend: this tool call ($TOOL_USE_ID) is already charged — another registered copy of this guard recorded it; not charged again." >&2
		# @mut dedupe
		return 0
	fi
	local budget=$((SPEND_BUDGET_EUR_7D * 100)) after=$((WINDOW_CENTS + total)) before_cents="$WINDOW_CENTS"
	local hafter=$((HETZNER_CENTS + htotal))
	for c in "${CHARGES[@]}"; do
		split_charge "$c"
		desc="$desc
    $CH_LABEL — EUR $(eur "$CH_CENTS") ($CH_ID${CH_PROV:+, $CH_PROV})"
	done
	if [ "$htotal" -gt 0 ] && [ "$hafter" -gt "$HETZNER_WEEKLY_CAP_CENTS" ]; then
		rmdir "$lock" 2>/dev/null
		refuse R-HETZNER "this command spends EUR $(eur "$htotal") on Hetzner:$desc" \
			"Rolling 7-day Hetzner total EUR $(eur "$HETZNER_CENTS") + EUR $(eur "$htotal") = EUR $(eur "$hafter"), over the Hetzner cap of EUR $(eur "$HETZNER_WEEKLY_CAP_CENTS") (maintainer ruling 2026-12-31; it was EUR 18 before). A Hetzner full bar is priced EUR $(hz_nightly_cents heavy 0; eur "$HZ_CENTS") at list prices (EUR $(hz_nightly_cents heavy 1; eur "$HZ_CENTS") with a rider). AWS and Azure run on credits with no weekly cap: prove it there (-f provider=aws|azure), or wait for the oldest Hetzner charge to leave the window (pnpm spend:status)."
	fi
	if [ "$after" -gt "$budget" ]; then
		rmdir "$lock" 2>/dev/null
		refuse R-BUDGET "this command costs EUR $(eur "$total"):$desc" \
			"Rolling 7-day total EUR $(eur "$WINDOW_CENTS") + EUR $(eur "$total") = EUR $(eur "$after"), over the EUR ${SPEND_BUDGET_EUR_7D} budget."
	fi
	local utc session
	utc="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
	session="${CLAUDE_CODE_SESSION_ID:-${CODEX_SESSION_ID:-}}"
	for c in "${CHARGES[@]}"; do
		split_charge "$c"
		# tool_use stays the LAST field: dedupe matches it anchored at the end of the line. provider
		# is written on every new line (empty when no one cloud's) so the Hetzner sum never has to
		# guess it from the rule again.
		if ! printf '{"ts":%s,"utc":"%s","cents":%s,"eur":"%s","rule":"%s","action":"%s","provider":"%s","session":"%s","cwd":"%s","tool_use":"%s"}\n' \
			"$NOW" "$utc" "$CH_CENTS" "$(eur "$CH_CENTS")" "$CH_ID" "$(json_str "$CH_LABEL")" "$(json_str "$CH_PROV")" "$(json_str "$session")" "$(json_str "$CWD")" "$TOOL_USE_ID" >>"$LEDGER" 2>/dev/null; then
			rmdir "$lock" 2>/dev/null
			# @mut ledger-append
			refuse R-LEDGER "could not append this charge to $LEDGER (a full disk, or the file vanished), so it cannot be recorded. Nothing was run."
		fi
	done
	# Read the charge BACK before saying it was taken: a write that "succeeded" into the void
	# (a ledger replaced by /dev/null, a filesystem that drops writes) must not count as recorded.
	if ! window_cents || [ "$WINDOW_CENTS" != $((before_cents + total)) ]; then
		rmdir "$lock" 2>/dev/null
		# @mut ledger-verify
		refuse R-LEDGER "the charge did not read back from $LEDGER (expected EUR $(eur $((before_cents + total))), read EUR $(eur "${WINDOW_CENTS:-0}")). Nothing was run."
	fi
	rmdir "$lock" 2>/dev/null
	echo "guard-spend: charged EUR $(eur "$total") — rolling 7-day total EUR $(eur "$after") of EUR ${SPEND_BUDGET_EUR_7D}; Hetzner EUR $(eur "$hafter") of EUR $(eur "$HETZNER_WEEKLY_CAP_CENTS")." >&2
}

# ── helpers ────────────────────────────────────────────────────────────────────────────────────
EXPORTS=""
env_lookup() { # <NAME> — ENV_VAL from the prefix, an earlier export, or the hook's env
	local name="$1" line
	ENV_VAL=""
	while IFS= read -r line; do
		case "$line" in "$name="*) ENV_VAL="${line#*=}" ;; esac
	done <<<"$EXPORTS$SEG_ENV"
	if [ -z "$ENV_VAL" ] && [ -n "${!name:-}" ]; then ENV_VAL="${!name}"; fi
	ENV_VAL="${ENV_VAL//\"/}"
	ENV_VAL="${ENV_VAL//\'/}"
}

nonflag_words() { # NF: words after TOK[0] that are neither flags nor a known flag's value
	local i n=${#TOK[@]} a skip=0
	NF=()
	for ((i = 1; i < n; i++)); do
		a="${TOK[$i]}"
		if [ "$skip" = 1 ]; then
			skip=0
			continue
		fi
		case "$a" in
		--profile | --region | --output | -o | --endpoint-url | --query | --color | --context | --project | --zone | \
			--subscription | -g | --resource-group | -n | --name | --format | --account | --configuration) skip=1 ;;
		-*) ;;
		*) NF+=("$a") ;;
		esac
	done
}

# ── rules ──────────────────────────────────────────────────────────────────────────────────────
# Anchored at the start of the segment: the program that RUNS must be pnpm/npm/yarn or the script
# itself — `git commit -m "… pnpm env:box …"` is text, and charging it would be a false spend.
# The third spelling is the public shim (`bash scripts/harness.sh env:box`), which `pnpm env:*` runs
# once the in-tree env.sh is gone and which execs this harness's scripts/env.sh (#8567).
ENVBOX_RE='^(pnpm|yarn|npm)[[:space:]]([^;&|]*[[:space:]])?env:box([[:space:]]|$)|^((ba)?sh[[:space:]]+)?[^[:space:]]*scripts/env\.sh[[:space:]]+box([[:space:]]|$)|^((ba)?sh[[:space:]]+)?[^[:space:]]*scripts/harness\.sh[[:space:]]+env:box([[:space:]]|$)'
TIMER_OFF_RE='^(pnpm|yarn|npm)[[:space:]]([^;&|]*[[:space:]])?env:timer[[:space:]]+off([[:space:]]|$)|^((ba)?sh[[:space:]]+)?[^[:space:]]*scripts/env\.sh[[:space:]]+timer[[:space:]]+off([[:space:]]|$)|^((ba)?sh[[:space:]]+)?[^[:space:]]*scripts/harness\.sh[[:space:]]+env:timer[[:space:]]+off([[:space:]]|$)'
LOCAL_E2E_RE='^((ba)?sh[[:space:]]+)?[^[:space:]]*scripts/e2e/(provisioning|keyless-db|registry|secrets)-e2e\.sh'
# A program that EDITS or REMOVES a file, for the plist/ledger/threshold rules.
MUTATORS=" rm mv cp sed perl tee truncate unlink shred plutil defaults chmod chflags ln install dd ed ex vi vim nano : "

# box_seg — sets BSEG: SEG with a leading npx/pnpx/bunx/corepack wrapper dropped and the program
# reduced to its basename, so `/opt/homebrew/bin/pnpm env:box`, `npx pnpm env:box` and
# `corepack pnpm env:box` all read as `pnpm env:box`.
box_seg() {
	local s="$SEG" first
	first="${s%%[[:space:]]*}"
	case "${first##*/}" in npx | pnpx | bunx | corepack)
		s="${s#"$first"}"
		s="${s#"${s%%[![:space:]]*}"}"
		first="${s%%[[:space:]]*}"
		;;
	esac
	# @mut box-wrapper
	s="${first##*/}${s#"$first"}"
	BSEG="$s"
}

rule_box() {
	box_seg
	if [[ "$BSEG" =~ $TIMER_OFF_RE ]]; then
		refuse R-REAP "\`env:timer off\` removes the only thing that reaps an idle box." \
			"The box bills by the hour it EXISTS (EUR 69.49/month left up). Reap by hand with pnpm env:reap --now; leave the timer on."
	fi
	if [[ "$BSEG" =~ $ENVBOX_RE ]]; then
		[ -f "$REAP_PLIST" ] ||
			refuse R-REAP "\`env:box\` with no reap LaunchAgent installed ($REAP_PLIST is missing)." \
				"Install the idle reaper first — pnpm env:timer — so a forgotten box dies within 90 minutes instead of billing all month."
		charge C-BOX 100 hetzner "env:box (sandbox bring-up)"
	fi
	return 0
}

# The threshold: SETTING it (a prefix or an export) or EDITING it with a file-mutating program.
# Mentioning it — a commit message, a grep — is text and passes.
rule_reap_settings() {
	local raw="$1" prog="${TOK[0]##*/}"
	case "$SEG_ENV$EXPORTS" in *ALETHIA_REAP_AFTER_MIN=*)
		refuse R-REAP "the command sets ALETHIA_REAP_AFTER_MIN, the idle threshold the reaper uses." \
			"Changing when the box is reaped changes what it costs; that is a reviewed change to scripts/env.sh, not a command."
		;;
	esac
	case "$raw" in *ALETHIA_REAP_AFTER_MIN*)
		case "$MUTATORS" in *" $prog "*)
			refuse R-REAP "\`$prog\` edits ALETHIA_REAP_AFTER_MIN, the idle threshold the reaper uses." \
				"Changing when the box is reaped changes what it costs; that is a reviewed change to scripts/env.sh, not a command."
			;;
		esac
		;;
	esac
	case "$raw" in *io.alethialabs.sandbox-reap*)
		if [ "$prog" = launchctl ]; then
			case "${TOK[1]:-}" in list | print) return 0 ;; esac
		else
			case "$MUTATORS" in *" $prog "*) ;; *) return 0 ;; esac
		fi
		refuse R-REAP "\`$prog\` changes the sandbox-reap LaunchAgent." \
			"pnpm env:timer [on|status] manages it; turning it off or editing it is the maintainer's."
		;;
	esac
	return 0
}

# Redirection onto the ledger or the plist, judged on the RAW segment BEFORE the inspection
# carve-out: `echo x > ~/.alethia/spend-ledger.jsonl` is an ordinary echo otherwise.
rule_redirect() {
	local raw="$1" t
	while [[ "$raw" =~ \>+[[:space:]]*([^[:space:]\>]+) ]]; do
		t="${BASH_REMATCH[1]}"
		raw="${raw#*"${BASH_REMATCH[0]}"}"
		case "$t" in
		*spend-ledger*) refuse R-LEDGER "a redirection overwrites the spend ledger, which would reset the budget." ;;
		*io.alethialabs.sandbox-reap*) refuse R-REAP "a redirection overwrites the sandbox-reap LaunchAgent." ;;
		esac
	done
	return 0
}

rule_ledger() {
	local raw="$1" a prog="${TOK[0]##*/}"
	case "$raw" in *spend-ledger*)
		case "$MUTATORS" in *" $prog "*)
			refuse R-LEDGER "\`$prog\` writes, moves or deletes the spend ledger." "Read it with pnpm spend:status."
			;;
		esac
		;;
	esac
	case "${TOK[0]##*/}" in rm | mv | unlink | shred | truncate)
		for a in "${TOK[@]:1}"; do
			case "$a" in -*) continue ;; esac
			cmdline_has_var "${a#\$HOME}" && continue
			cmdline_abspath "$a" "${DIR:-/}"
			case "$LEDGER" in "$ABSPATH" | "$ABSPATH"/*)
				refuse R-LEDGER "\`${TOK[0]} $a\` deletes the spend ledger, which would reset the budget."
				;;
			esac
		done
		;;
	esac
	return 0
}

# gh workflow run <workflow> [flags] — price it, or refuse it.
rule_workflow() {
	local rest wf="" inputs=() i n a k v
	rest="${SEG#*workflow}"
	rest="${rest#"${rest%%[![:space:]]*}"}"
	rest="${rest#run}"
	rest="${rest#"${rest%%[![:space:]]*}"}"
	case "$rest" in
	\"*)
		wf="${rest#\"}"
		wf="${wf%%\"*}"
		;;
	\'*)
		wf="${rest#\'}"
		wf="${wf%%\'*}"
		;;
	*) wf="${rest%%[[:space:]]*}" ;;
	esac
	# flags precede the workflow too (`gh workflow run --ref dev x.yml`): find the first non-flag
	case "$wf" in -*)
		n=${#TOK[@]}
		wf=""
		for ((i = 3; i < n; i++)); do
			a="${TOK[$i]}"
			case "$a" in
			--ref | -r | --repo | -R) i=$((i + 1)) ;;
			-f | -F | --field | --raw-field) i=$((i + 1)) ;;
			-*) ;;
			*)
				wf="$a"
				break
				;;
			esac
		done
		;;
	esac
	if [ -z "$wf" ]; then
		charge C-UNKNOWN 100 "" "gh workflow run (no workflow the guard can read)"
		return 0
	fi
	local file="$wf"
	case "$wf" in
	*.yml | *.yaml) file="${wf##*/}" ;;
	*[!0-9]*)
		file="$(wf_file_for_name "$wf")"
		;;
	*)
		charge C-UNKNOWN 100 "" "gh workflow run $wf (numeric workflow id, not priceable)"
		return 0
		;;
	esac
	local class
	class="$(wf_class "$file")"
	case "$class" in
	free | prod) return 0 ;;
	unknown)
		charge C-UNKNOWN 100 "" "gh workflow run $wf (not in guard-spend.sh's workflow table)"
		return 0
		;;
	esac
	# A credit-only workflow runs on aws/azure whatever its inputs: free, and no surcharge.
	if [ "$class" = credit ]; then
		charge C-CREDIT 0 "" "gh workflow run $file (aws/azure only, credit-funded)"
		return 0
	fi
	# Inputs on stdin cannot be read: surcharge, then price the -f inputs that ARE visible as usual.
	case " $SEG " in *" --json"*)
		charge C-UNKNOWN 100 "" "gh workflow run $file --json (inputs on stdin, unread)"
		;;
	esac
	# collect the -f/-F inputs
	n=${#TOK[@]}
	for ((i = 3; i < n; i++)); do
		a="${TOK[$i]}"
		case "$a" in
		-f | -F | --field | --raw-field) inputs+=("${TOK[$((i + 1))]:-}") && i=$((i + 1)) ;;
		--field=* | --raw-field=*) inputs+=("${a#*=}") ;;
		-f?* | -F?*) inputs+=("${a#-?}") ;;
		esac
	done
	if [ "$class" = ai ]; then
		charge C-AI 10 "" "gh workflow run $file"
		return 0
	fi
	if [ "$class" = browseragent ]; then
		local runs=3
		for a in "${inputs[@]}"; do
			# @mut-sub browser-runs s/runs="\$\{a#runs=\}"/runs=3/
			case "$a" in runs=[1-9] | runs=[1-9][0-9]) runs="${a#runs=}" ;; esac
		done
		charge C-BROWSER-AGENT $((700 * runs)) "" "gh workflow run $file (runs=$runs × EUR 7)"
		return 0
	fi
	if [ "$class" = byomysql ]; then
		charge C-BYOMYSQL 200 "" "gh workflow run $file"
		return 0
	fi
	if [ "$class" = drill ]; then
		charge C-DRILL 100 "" "gh workflow run $file"
		return 0
	fi
	if [ "$class" = selfhost ]; then
		charge C-SELFHOST $C_SELFHOST_CENTS hetzner "gh workflow run $file"
		return 0
	fi
	# nightly
	local heavy=0 keyless=0 grid=0 names="" maxcfg=0 provider="" shape=floor rider=0
	for a in "${inputs[@]}"; do
		k="${a%%=*}"
		v="${a#*=}"
		# GitHub coerces a boolean input case-insensitively, so `full_bar=TRUE` is a true
		# @mut nightly-case
		v="$(printf '%s' "$v" | tr '[:upper:]' '[:lower:]')"
		case "$k=$v" in
		provider=?*)
			provider="$v"
			;;
		alibaba_allow_prepaid=true)
			refuse R-NIGHTLY "e2e-nightly with alibaba_allow_prepaid=true buys a PREPAID resource (~USD 150/month, a teardown may not refund it)." ;;
		azure_redis_allow_known_bad=true)
			refuse R-NIGHTLY "e2e-nightly with azure_redis_allow_known_bad=true buys an apply in a region with a MEASURED capacity failure (orphan risk, #3078)." ;;
		full_bar=true | dimension=maxconfig | dimension=addons | dimension=full)
			# full_bar=true and dimension=full|maxconfig|addons are the same max-config run: once.
			if [ "$maxcfg" = 0 ]; then
				maxcfg=1
				heavy=$((heavy + 1))
				names="$names $k"
			fi
			shape=heavy
			;;
		fabric_demo=true)
			heavy=$((heavy + 1))
			names="$names $k"
			rider=1
			[ "$shape" = heavy ] || shape=demo
			;;
		secrets_xacct=true | xacct_registry=true)
			heavy=$((heavy + 1))
			names="$names $k"
			# @mut hz-rider
			rider=1
			;;
		dimension=templates)
			case "$shape" in floor) shape=templates ;; esac
			;;
		dimension=golden)
			# its own hetzner shape (hz_nightly_cents golden); not heavy and not a rider. Off hetzner
			# it changes nothing: aws/azure stay C-CREDIT, and any other cloud (gcp, which the app's
			# golden preflight refuses) keeps the 50-cent no-heavy-input price.
			case "$shape" in floor) shape=golden ;; esac
			;;
		cli_demo_grid=true)
			heavy=$((heavy + 1))
			grid=1
			names="$names $k"
			;;
		keyless_db=?*)
			# Priced from a measurement, not the max-config midpoint (see C-NIGHTLY above).
			if [ "$keyless" = 0 ]; then
				keyless=1
				names="$names $k"
			fi
			rider=1
			;;
		esac
	done
	# The providers the run reaches: cli_demo_grid ignores `provider` and runs four; otherwise the
	# one named, or the input's default, hetzner. Each leg is its own job and its own cluster, so each
	# is priced on its own: a credit-funded one is C-CREDIT at 0; hetzner from its list prices (one
	# cluster of the run's largest shape for the job's timeout, hz_nightly_cents); any other paid
	# cloud (gcp, alibaba — not yet re-priced) 50 + 1500 per heavy input + 300 for keyless_db.
	local plist p cents
	if [ "$grid" = 1 ]; then plist="hetzner aws gcp azure"; else plist="${provider:-hetzner}"; fi
	for p in $plist; do
		# @mut-sub credit-nightly s/is_credit "\$p"/false/
		if is_credit "$p"; then
			charge C-CREDIT 0 "$p" "gh workflow run e2e-nightly.yml (provider=$p, credit-funded:${names:- floor only})"
			continue
		fi
		if [ "$p" = hetzner ]; then
			# the grid's hetzner leg is the cli-demo dimension on the floor shape
			[ "$grid" = 1 ] && [ "$shape" != heavy ] && shape=floor
			hz_nightly_cents "$shape" "$rider"
			charge C-NIGHTLY "$HZ_CENTS" hetzner "gh workflow run e2e-nightly.yml (provider=hetzner: $shape shape, $([ "$rider" = 1 ] && echo $HZ_NIGHTLY_RIDER_MIN || echo $HZ_NIGHTLY_MIN) min at Hetzner list prices:${names:- none})"
			continue
		fi
		# @mut-sub civo-nightly s/"\$p" = civo/"\$p" = never/
		if [ "$p" = civo ] && [ "$heavy" = 0 ] && [ "$keyless" = 0 ]; then
			charge C-NIGHTLY "$C_CIVO_NIGHTLY_CENTS" civo "gh workflow run e2e-nightly.yml (provider=civo: floor, one g4s.kube.medium for up to 4 h at Civo list prices)"
			continue
		fi
		cents=$((50 + heavy * 1500 + keyless * 300))
		charge C-NIGHTLY "$cents" "$p" "gh workflow run e2e-nightly.yml (provider=$p: floor + $heavy heavy + $keyless keyless:${names:- none})"
	done
}

wf_file_for_name() { # <workflow name> — print the file whose `name:` it is (or the name back)
	# ALETHIA_APP_DIR first: a copy of this hook outside the app checkout (#7975) reads the app's
	# workflows. Unset, the resolution is unchanged (#8054).
	local root="${ALETHIA_APP_DIR:-${CLAUDE_PROJECT_DIR:-$HOOK_DIR/../../app}}" f
	f="$(grep -lE "^name:[[:space:]]*[\"']?$(printf '%s' "$1" | sed 's/[][\.*^$(){}?+|/]/\\&/g')[\"']?[[:space:]]*$" "$root"/.github/workflows/*.yml 2>/dev/null | head -1)"
	if [ -n "$f" ]; then printf '%s' "${f##*/}"; else printf '%s' "$1"; fi
}

# gh run rerun [<run-id>] [--failed] [--job <id>] — price it from the run's own workflow.
# gh_lookup <out-var> <gh args…> — run a read-only gh lookup; on failure set GH_ERR to gh's own
# error line (`HTTP 404: Not Found …`) and return 1. On an HTTP error gh prints the JSON error
# body on STDOUT, so the output is never trusted unless gh exited 0.
gh_lookup() {
	local __var="$1" __out __err __rc
	shift
	__err="$(mktemp "${TMPDIR:-/tmp}/alethia-gh-err.XXXXXX")"
	__out="$(cd "${DIR:-.}" 2>/dev/null && gh "$@" 2>"$__err")"
	__rc=$?
	GH_ERR="$(grep -v '^[[:space:]]*$' "$__err" | head -1)"
	rm -f "$__err"
	if [ "$__rc" != 0 ]; then
		printf -v "$__var" '%s' ""
		[ -n "$GH_ERR" ] || GH_ERR="gh exited $__rc"
		return 1
	fi
	printf -v "$__var" '%s' "$__out"
}

# rerun_repo <owner/repo> — the repository a rerun's `-R/--repo` names (before or after `rerun`).
rerun_repo() { RERUN_REPO="$1"; }

rule_rerun() {
	local i n=${#TOK[@]} a id="" job="" failed=0 info wf ev cls repo jobs count=0 per cents
	RERUN_REPO="$CMDLINE_GH_REPO"
	for ((i = 3; i < n; i++)); do
		a="${TOK[$i]}"
		case "$a" in
		-R | --repo)
			# @mut rerun-repo-after
			rerun_repo "${TOK[$((i + 1))]:-}"
			i=$((i + 1))
			;;
		--repo=*) rerun_repo "${a#--repo=}" ;;
		-R?*) rerun_repo "${a#-R}" ;;
		--failed) failed=1 ;;
		-j | --job)
			job="${TOK[$((i + 1))]:-}"
			i=$((i + 1))
			;;
		--job=*) job="${a#--job=}" ;;
		-*) ;;
		*) [ -n "$id" ] || id="$a" ;;
		esac
	done
	repo="${RERUN_REPO:-"{owner}/{repo}"}"
	if [ -z "$id" ] && [ -n "$job" ]; then
		case "$job" in *[!0-9]*) refuse R-RERUN "\`gh run rerun --job $job\`: the job id is not a number the guard can look up." ;; esac
		gh_lookup id api "repos/$repo/actions/jobs/$job" --jq '.run_id' ||
			refuse R-RERUN "could not look up job $job to find its run, so the rerun cannot be priced: $GH_ERR"
	fi
	case "$id" in "" | *[!0-9]*)
		# @mut rerun-noid
		refuse R-RERUN "\`gh run rerun ${id:-<no id>}\`: the run id is not a literal number the guard can look up before the command runs, so the rerun cannot be priced." \
			"Resolve the id in one command, then rerun it by number in the next: gh run rerun <run-id> [--failed]"
		;;
	esac
	if ! gh_lookup info api "repos/$repo/actions/runs/$id" --jq '.path + " " + .event'; then
		# @mut rerun-lookup-error
		refuse R-RERUN "could not look up run $id${RERUN_REPO:+ in $RERUN_REPO}, so the rerun cannot be priced: $GH_ERR"
	fi
	wf="${info%% *}"
	ev="${info#* }"
	wf="${wf%%@*}"
	wf="${wf##*/}"
	if [ -z "$info" ] || [ -z "$wf" ]; then
		# @mut rerun-lookup
		refuse R-RERUN "could not look up run $id (offline, or not a run in ${RERUN_REPO:-this repository}), so the rerun cannot be priced."
	fi
	cls="$(wf_class "$wf")"
	case "$cls" in
	free | prod) return 0 ;;
	unknown)
		charge C-UNKNOWN 100 "" "gh run rerun $id ($wf, not in guard-spend.sh's workflow table)"
		return 0
		;;
	ai)
		charge C-RERUN 10 "" "gh run rerun $id ($wf)"
		return 0
		;;
	byomysql)
		charge C-RERUN 200 "" "gh run rerun $id ($wf)"
		return 0
		;;
	drill)
		charge C-RERUN 100 "" "gh run rerun $id ($wf)"
		return 0
		;;
	selfhost)
		charge C-RERUN $C_SELFHOST_CENTS hetzner "gh run rerun $id ($wf)"
		return 0
		;;
	credit)
		charge C-CREDIT 0 "" "gh run rerun $id ($wf, aws/azure only, credit-funded)"
		return 0
		;;
	browseragent)
		# The run object carries no inputs: priced at the default runs=3.
		charge C-RERUN 2100 "" "gh run rerun $id ($wf, the default runs=3 × EUR 7)"
		return 0
		;;
	esac
	# nightly: one charge per Provision job the rerun runs again
	gh_lookup jobs run view "$id" ${RERUN_REPO:+-R "$RERUN_REPO"} --json jobs \
		--jq '.jobs[] | "\(.databaseId)\t\(.conclusion)\t\(.name)"' ||
		refuse R-RERUN "could not list the jobs of run $id, so the rerun cannot be priced: $GH_ERR"
	[ -n "$jobs" ] || refuse R-RERUN "run $id lists no jobs, so the rerun cannot be priced."
	# Per provider, read from the job name's trailing "(<provider>)"; none ⇒ hetzner, the default.
	local jid conc name prov provs="" credit=""
	while IFS=$'\t' read -r jid conc name; do
		case "$name" in Provision*) ;; *) continue ;; esac
		if [ -n "$job" ]; then
			[ "$jid" = "$job" ] || continue
		elif [ "$failed" = 1 ]; then
			case "$conc" in failure | cancelled | timed_out | startup_failure) ;; *) continue ;; esac
		fi
		prov=hetzner
		[[ "$name" =~ \(([a-z]+)\)[[:space:]]*$ ]] && prov="${BASH_REMATCH[1]}"
		# @mut-sub credit-rerun s/is_credit "\$prov"/false/
		if is_credit "$prov"; then
			credit="$credit $prov"
			continue
		fi
		provs="$provs $prov"
	done <<<"$jobs"
	[ -z "$credit" ] || charge C-CREDIT 0 "" "gh run rerun $id (e2e-nightly, credit-funded Provision job(s):$credit)"
	# A run object carries no inputs. A SCHEDULED run is the floor dimension, but a standing repo
	# variable (E2E_KEYLESS_DB, E2E_FABRIC_DEMO, …) can add a rider, so its hetzner job is priced as the
	# floor at the rider timeout; a DISPATCHED one may have been anything, so the heavy shape at the
	# rider timeout. Other paid clouds keep 50 / 1550.
	local hzper
	if [ "$ev" = schedule ]; then
		per=50
		hz_nightly_cents floor 1
	else
		per=1550
		hz_nightly_cents heavy 1
	fi
	hzper=$HZ_CENTS
	for prov in $(printf '%s\n' $provs | sort -u); do
		count="$(printf '%s\n' $provs | grep -cx "$prov")"
		if [ "$prov" = hetzner ]; then
			# @mut-sub hz-rerun s/count \* hzper/count * per/
			cents=$((count * hzper))
		elif [ "$prov" = civo ]; then
			# civo runs the floor only, dispatched or not (the app workflow's gate refuses the rest).
			# @mut-sub civo-rerun s/C_CIVO_NIGHTLY_CENTS/per/
			cents=$((count * C_CIVO_NIGHTLY_CENTS))
		else
			cents=$((count * per))
		fi
		charge C-RERUN "$cents" "$prov" "gh run rerun $id (e2e-nightly, $count Provision job(s) on $prov, $ev run)"
	done
	return 0
}

rule_gh() {
	local sub="${TOK[1]:-}" verb="${TOK[2]:-}" a i n path=""
	case "$sub" in
	workflow) [ "$verb" = run ] && rule_workflow ;;
	run) [ "$verb" = rerun ] && rule_rerun ;;
	api)
		n=${#TOK[@]}
		for ((i = 2; i < n; i++)); do
			a="${TOK[$i]}"
			case "$a" in
			-X | --method | -H | --header | -f | -F | --field | --raw-field | -q | --jq | --input | -t | --template) i=$((i + 1)) ;;
			-*) ;;
			*)
				path="$a"
				break
				;;
			esac
		done
		path="${path#/}"
		# A raw dispatch carries its inputs as -f inputs[...]=…, which are not read: a priced
		# workflow is charged its no-input price plus C-UNKNOWN, an unknown one C-UNKNOWN.
		if [[ "$path" =~ actions/workflows/([^/]+)/dispatches ]]; then
			local f="${BASH_REMATCH[1]}"
			case "$(wf_class "$f")" in
			free | prod) return 0 ;;
			# the nightly's provider is among the unread inputs: hetzner, its default, is the conservative read
			nightly)
				hz_nightly_cents floor 0
				charge C-NIGHTLY "$HZ_CENTS" hetzner "gh api …/workflows/$f/dispatches (hetzner floor)"
				;;
			ai) charge C-AI 10 "" "gh api …/workflows/$f/dispatches" ;;
			browseragent) charge C-BROWSER-AGENT 2100 "" "gh api …/workflows/$f/dispatches (runs unread: the default 3)" ;;
			byomysql) charge C-BYOMYSQL 200 "" "gh api …/workflows/$f/dispatches" ;;
			drill) charge C-DRILL 100 "" "gh api …/workflows/$f/dispatches" ;;
			selfhost) charge C-SELFHOST $C_SELFHOST_CENTS hetzner "gh api …/workflows/$f/dispatches" ;;
			credit)
				charge C-CREDIT 0 "" "gh api …/workflows/$f/dispatches (aws/azure only, credit-funded)"
				return 0
				;;
			esac
			charge C-UNKNOWN 100 "" "gh api …/workflows/$f/dispatches (inputs unread, or workflow not in the table)"
		fi
		;;
	esac
	return 0
}

rule_hcloud() {
	nonflag_words
	local res="${NF[0]:-}" verb="${NF[1]:-}" ctx="" i n=${#TOK[@]}
	case "$res" in "" | context | version | completion | config | help) return 0 ;; esac
	case "$verb" in "" | list | describe | help | ip | ssh | metrics) return 0 ;; esac
	for ((i = 1; i < n; i++)); do
		case "${TOK[$i]}" in
		--context) ctx="${TOK[$((i + 1))]:-}" ;;
		--context=*) ctx="${TOK[$i]#--context=}" ;;
		esac
	done
	if [ -z "$ctx" ]; then
		env_lookup HCLOUD_CONTEXT
		ctx="$ENV_VAL"
	fi
	env_lookup HCLOUD_TOKEN
	[ -z "$ENV_VAL" ] || refuse R-HCLOUD "\`hcloud $res $verb\` with HCLOUD_TOKEN set — a token overrides the context, so the project is unknown."
	case "$ctx" in
	alethia-e2e | alethia-sandbox) ;;
	alethia-console-prod)
		# Prod RECOVERY only (maintainer, 2026-12-17, after the tunnel outage): open/close the
		# firewall and power-cycle the box. Anything else on prod stays the maintainer's.
		case "$res $verb" in
		"firewall add-rule" | "firewall delete-rule" | "firewall replace-rules" | \
			"server reboot" | "server reset" | "server poweron" | "server poweroff" | "server shutdown") ;;
		*) refuse R-HCLOUD "\`hcloud --context $ctx $res $verb\` is not a recovery action on prod." \
			"On alethia-console-prod agents may only change firewall rules and power-cycle the server." ;;
		esac ;;
	"") refuse R-HCLOUD "\`hcloud $res $verb\` without --context." \
		"The default hcloud context on this Mac is ANOTHER company's production. Name a disposable project: --context alethia-e2e or --context alethia-sandbox." ;;
	*) refuse R-HCLOUD "\`hcloud --context $ctx $res $verb\` mutates a project that is not disposable." \
		"Only alethia-e2e and alethia-sandbox are agents' to change." ;;
	esac
	[ "$verb" = create ] || return 0
	# What a create BUYS, at list prices (see HETZNER LIST PRICES). A hand-made disposable resource is
	# assumed to live a day (24 h) unless it is billed by the month; metadata costs nothing.
	local typ="" size="" e4 hcents=""
	for ((i = 1; i < n; i++)); do
		case "${TOK[$i]}" in
		--type) typ="${TOK[$((i + 1))]:-}" ;;
		--type=*) typ="${TOK[$i]#--type=}" ;;
		--size) size="${TOK[$((i + 1))]:-}" ;;
		--size=*) size="${TOK[$i]#--size=}" ;;
		esac
	done
	case "$res" in
	# @mut-sub hcloud-metadata-free s/return 0 ;;/;;/
	ssh-key | firewall | network | placement-group | certificate | zone | context) return 0 ;;
	server)
		e4="$(hz_type_e4 "$typ")"
		# an unreadable or unknown type: the flat EUR 1.00 this rule charged before re-pricing
		[ -n "$e4" ] && hcents=$((((e4 + HZ_E4_IPV4) * 24 * HZ_MARGIN_PCT + 9999) / 10000))
		;;
	load-balancer)
		case "$typ" in
		lb11 | "") e4=$HZ_E4_LB11 ;;
		lb21) e4=336 ;;
		lb31) e4=681 ;;
		*) e4="" ;;
		esac
		[ -n "$e4" ] && hcents=$((((e4 + HZ_E4_IPV4) * 24 * HZ_MARGIN_PCT + 9999) / 10000))
		;;
	volume)
		# EUR 0.0572 per GB-month, a whole month: an hcloud volume is the one thing guard-destroy
		# cannot back up, so it is not assumed short-lived. Size unread: 10 GB, the CLI's minimum.
		case "$size" in "" | *[!0-9]*) size=10 ;; esac
		hcents=$(((size * 572 * HZ_MARGIN_PCT + 9999) / 10000))
		;;
	primary-ip) hcents=$(((50 * HZ_MARGIN_PCT + 99) / 100)) ;;   # EUR 0.50/month IPv4 (IPv6 is free)
	floating-ip) hcents=$(((300 * HZ_MARGIN_PCT + 99) / 100)) ;; # EUR 3.00/month IPv4
	esac
	charge C-HCLOUD "${hcents:-100}" hetzner "hcloud --context $ctx $res create${typ:+ --type $typ}"
	return 0
}

# rule_cloudprice <prog> — charge C-CLOUDCREATE for the expensive create verbs named in the price
# table. Every other aws/gcloud/az/aliyun command — a read, or any other write — is free.
rule_cloudprice() {
	local prog="$1" a b c hit=0
	nonflag_words
	a="${NF[0]:-}"
	b="${NF[1]:-}"
	c="${NF[2]:-}"
	case "$prog" in
	aws)
		case "$a $b" in
		"ec2 run-instances" | "ec2 create-nat-gateway" | "eks create-cluster" | "eks create-nodegroup" | \
			"rds create-db-instance" | "rds create-db-cluster" | "elasticache create-"* | "opensearch create-domain")
			hit=1
			;;
		esac
		;;
	gcloud)
		# a release track precedes the group: `gcloud beta container clusters create`
		case "$a" in alpha | beta)
			a="$b"
			b="$c"
			c="${NF[3]:-}"
			;;
		esac
		case "$a $b $c" in
		"container clusters create" | "compute instances create" | "sql instances create") hit=1 ;;
		esac
		;;
	az)
		case "$a $b" in "aks create" | "vm create" | "redis create") hit=1 ;; esac
		case "$a $b $c" in "postgres flexible-server create" | "mysql flexible-server create") hit=1 ;; esac
		;;
	aliyun)
		case "$a" in cs | ecs | rds)
			case "$b" in Create* | create-*) hit=1 ;; esac
			;;
		esac
		case "$a $b" in "ecs RunInstances" | "ecs run-instances") hit=1 ;; esac
		;;
	esac
	[ "$hit" = 1 ] || return 0
	# aws and az creates draw on the AWS / Azure credits (ruling 2026-12-20): recorded at 0.
	case "$prog" in
	# @mut-sub credit-cloudcreate s/aws \| az/nomatch/
	aws | az) charge C-CREDIT 0 "${prog/az/azure}" "$prog ${NF[*]:0:4} (cloud create, credit-funded)" ;;
	*) charge C-CLOUDCREATE 500 "" "$prog ${NF[*]:0:4} (cloud create)" ;;
	esac
	return 0
}

# ── main ───────────────────────────────────────────────────────────────────────────────────────
# Words that mark a payload the guard would price or refuse; used only when jq is missing.
NOJQ_RE='env:box|env:timer|env\.sh|workflow run|run rerun|-e2e\.sh|hcloud|aws |gcloud|az |aliyun|REAP_AFTER|sandbox-reap|spend-ledger|actions/workflows'

main() {
	PAYLOAD="$(cat)"
	cmdline_read_payload <<<"$PAYLOAD"
	if [ -n "$CMDLINE_NO_JQ" ]; then
		if [[ "$CMDLINE_RAW" =~ $NOJQ_RE ]]; then
			# @mut nojq
			refuse R-NOJQ "jq is not installed, so the guard cannot read this command, and it mentions a priced or refused action (${BASH_REMATCH[0]})." \
				"Install jq (brew install jq), then run it again."
		fi
		exit 0
	fi
	[ -n "$CMD" ] || exit 0
	case "$CMD" in
	*env:box* | *env.sh* | *env:timer* | *REAP_AFTER* | *sandbox-reap* | *workflow* | *rerun* | *hcloud* | *aws* | \
		*gcloud* | *az* | *aliyun* | *-e2e.sh* | *spend-ledger* | *.alethia*) ;;
	*) exit 0 ;;
	esac
	cmdline_split "$CMD"
	DIR="$CWD"
	local raw prog
	for raw in "${SEGS[@]}"; do
		cmdline_normalise "$raw"
		case "$raw" in *\>*) rule_redirect "$raw" ;; esac
		if [ ${#TOK[@]} -eq 0 ]; then
			[ -n "$SEG_ENV" ] && EXPORTS="$EXPORTS$SEG_ENV"
			rule_reap_settings "$raw"
			continue
		fi
		prog="${TOK[0]##*/}"
		if [ "$prog" = export ]; then
			local a
			for a in "${TOK[@]:1}"; do
				case "$a" in *=*) EXPORTS="$EXPORTS$a"$'\n' ;; esac
			done
			rule_reap_settings "$raw"
			continue
		fi
		if [ "$prog" = cd ]; then
			case "${TOK[1]:-}" in /*) DIR="${TOK[1]}" ;; esac
			continue
		fi
		cmdline_is_inspect && continue
		rule_reap_settings "$raw"
		rule_ledger "$raw"
		rule_box
		if [[ "$SEG" =~ $LOCAL_E2E_RE ]]; then
			local lprov=""
		case "$SEG" in *hetzner*) lprov=hetzner ;; esac
		if [ "$lprov" = hetzner ]; then
			# a local run has no job timeout: the heavy shape at the rider bound, as a dispatch's worst
			hz_nightly_cents heavy 1
			charge C-LOCALE2E "$HZ_CENTS" hetzner "${BASH_REMATCH[0]} (local real-cloud e2e, Hetzner list prices)"
		else
			charge C-LOCALE2E 1500 "" "${BASH_REMATCH[0]} (local real-cloud e2e)"
		fi
		fi
		case "$prog" in
		gh) rule_gh ;;
		hcloud) rule_hcloud ;;
		aws | gcloud | az | aliyun) rule_cloudprice "$prog" ;;
		esac
	done
	settle
	exit 0
}

# ── REPRICING (2026-12-22): reconciliation lines, never a rewrite ──────────────────────────────
# The ledger is append-only, so a charge booked under an older, over-cautious price table stays as
# it was booked. `guard-spend.sh --reprice` re-derives each charge STILL IN THE WINDOW under the
# CURRENT table and, where the current price is LOWER and the derivation is UNAMBIGUOUS, appends a
# reconciliation line:
#   {"ts":<the ORIGINAL charge's ts>, "cents":<new − booked, negative>, "rule":"C-REPRICE",
#    "provider":<the provider the original was attributed to>, "ref":<sha256 of the original line>, …}
# and, when the work moved to another provider (a legacy rerun whose job was azure, say), a second
# line crediting it there. Properties, each deliberate:
#   · the original line is untouched; the line says what it reverses and why, by hash;
#   · it carries the ORIGINAL ts, so the credit leaves the window together with the charge — a
#     negative line can never outlive what it offsets;
#   · it is idempotent (a ref already reconciled is skipped) and runs under the ledger lock;
#   · it only LOWERS: re-pricing corrects over-booked estimates; raising an admitted charge after the
#     fact would refuse work nobody could have priced at the time. A charge that cannot be
#     re-derived without guessing keeps its booked price — a floor with no recorded dimension (it
#     might have been `templates`), a multi-provider legacy line, a create whose type was not
#     recorded, a rerun whose run can no longer be looked up;
#   · nothing an agent types can change the amount: the table and the recorded action decide it.
# Window totals floor at 0. `--status` shows booked and re-priced totals side by side.

# reprice_derive <json line> — sets RP_NEW (cents under the current table), RP_PROV (the provider
# that work is attributed to now) and RP_WHY; returns 1 when the line cannot be re-derived
# unambiguously. Needs gh only for a legacy e2e-nightly rerun line.
reprice_derive() {
	local line="$1" rule act prov names f id ev n shape rider jobs jprov cnt
	rule="$(jq -r '.rule // ""' <<<"$line")"
	act="$(jq -r '.action // ""' <<<"$line")"
	prov="$(jq -r 'if has("provider") then .provider else "-" end' <<<"$line")"
	RP_NEW="" RP_PROV="$prov" RP_WHY=""
	case "$act" in *"Hetzner list prices"*) return 1 ;; esac
	case "$rule" in
	C-NIGHTLY)
		if [[ "$act" =~ provider=([a-z]+) ]]; then
			[ "${BASH_REMATCH[1]}" = hetzner ] || return 1
		else
			# legacy: one provider, and that provider unrecorded — hetzner, the input's default
			[[ "$act" == *"× 1 provider(s)"* ]] || return 1
		fi
		names="${act##*: }"
		names="${names%)}"
		case " $names " in *" cli_demo_grid "*) return 1 ;; esac
		shape="" rider=0
		case " $names " in *" full_bar "* | *" dimension "*) shape=heavy ;; *" fabric_demo "*) shape=demo ;; esac
		case " $names " in *" fabric_demo "* | *" secrets_xacct "* | *" xacct_registry "* | *" keyless_db "*) rider=1 ;; esac
		# @mut reprice-floor-ambiguous
		[ -n "$shape" ] || return 1
		hz_nightly_cents "$shape" "$rider"
		RP_NEW=$HZ_CENTS RP_PROV=hetzner RP_WHY="hetzner $shape shape$([ "$rider" = 1 ] && echo ', rider bound') at list prices"
		;;
	C-SELFHOST)
		RP_NEW=$C_SELFHOST_CENTS RP_PROV=hetzner RP_WHY="selfhost-nightly at list prices"
		;;
	C-HCLOUD)
		[[ "$act" =~ hcloud\ --context\ [a-z0-9-]+\ ([a-z-]+)\ create ]] || return 1
		case "${BASH_REMATCH[1]}" in
		ssh-key | firewall | network | placement-group | certificate | zone) RP_NEW=0 RP_PROV=hetzner RP_WHY="${BASH_REMATCH[1]} is metadata: free" ;;
		*) return 1 ;;
		esac
		;;
	C-LOCALE2E)
		case "$act" in *hetzner*) ;; *) return 1 ;; esac
		hz_nightly_cents heavy 1
		RP_NEW=$HZ_CENTS RP_PROV=hetzner RP_WHY="local hetzner e2e at list prices"
		;;
	C-UNKNOWN | C-ONECLICK)
		if [[ "$act" =~ workflows/([A-Za-z0-9._-]+\.ya?ml)/dispatches ]] || [[ "$act" =~ workflow\ run\ ([A-Za-z0-9._-]+\.ya?ml) ]] ||
			[[ "$act" =~ rerun\ [0-9]+\ \(([A-Za-z0-9._-]+\.ya?ml) ]]; then
			f="${BASH_REMATCH[1]}"
		else
			return 1
		fi
		case "$(wf_class "$f")" in
		free | prod) RP_NEW=0 RP_PROV="" RP_WHY="$f is class $(wf_class "$f") now: free" ;;
		credit) RP_NEW=0 RP_PROV="" RP_WHY="$f runs on aws/azure credits (C-CREDIT)" ;;
		*) return 1 ;;
		esac
		;;
	C-RERUN)
		if [[ "$act" =~ rerun\ [0-9]+\ \(selfhost-nightly ]]; then
			RP_NEW=$C_SELFHOST_CENTS RP_PROV=hetzner RP_WHY="selfhost-nightly rerun at list prices"
			return 0
		fi
		[[ "$act" =~ rerun\ ([0-9]+)\ \(e2e-nightly,\ ([0-9]+)\ Provision\ job\(s\)(\ on\ ([a-z]+))?,\ ([a-z_]+)\ run\) ]] || return 1
		id="${BASH_REMATCH[1]}" n="${BASH_REMATCH[2]}" jprov="${BASH_REMATCH[4]}" ev="${BASH_REMATCH[5]}"
		if [ "$ev" = schedule ]; then hz_nightly_cents floor 1; else hz_nightly_cents heavy 1; fi
		if [ -n "$jprov" ]; then
			[ "$jprov" = hetzner ] || return 1
			RP_NEW=$((n * HZ_CENTS)) RP_PROV=hetzner RP_WHY="$n hetzner Provision job(s), $ev run, at list prices"
			return 0
		fi
		# Legacy: the line did not record which clouds' jobs it reran. Ask the run (read-only): the
		# Provision jobs' trailing "(<provider>)". Priced as the n DEAREST paid jobs of the run, so a
		# `--failed` subset is never under-priced; credit-funded jobs cost 0.
		gh_lookup jobs run view "$id" -R "${REPRICE_REPO:-alethialabs-io/alethialabs}" --json jobs \
			--jq '.jobs[] | "\(.databaseId)\t\(.conclusion)\t\(.name)"' || return 1
		local name per prices="" paid=""
		while IFS=$'\t' read -r _ _ name; do
			case "$name" in Provision*) ;; *) continue ;; esac
			jprov=hetzner
			[[ "$name" =~ \(([a-z]+)\)[[:space:]]*$ ]] && jprov="${BASH_REMATCH[1]}"
			if is_credit "$jprov"; then per=0
			elif [ "$jprov" = hetzner ]; then per=$HZ_CENTS
			elif [ "$ev" = schedule ]; then per=50
			else per=1550
			fi
			prices="$prices$per $jprov"$'\n'
			[ "$per" -gt 0 ] && paid="$paid $jprov"
		done <<<"$jobs"
		[ -n "$prices" ] || return 1
		cnt=0 RP_NEW=0
		while read -r per jprov; do
			[ -n "$per" ] || continue
			[ "$cnt" -lt "$n" ] || break
			RP_NEW=$((RP_NEW + per))
			cnt=$((cnt + 1))
		done < <(printf '%s' "$prices" | sort -rn)
		# all the dearest n on one paid cloud, or all free: attribute there; mixed paid clouds: keep
		local uniq
		uniq="$(printf '%s\n' $paid | sort -u | grep -v '^$')"
		if [ "$(printf '%s' "$uniq" | grep -c .)" -gt 1 ]; then return 1; fi
		RP_PROV="$uniq"
		RP_WHY="run $id's Provision jobs are$( [ -n "$paid" ] && echo "$paid" || echo ' credit-funded only' ) ($ev run), at the current table"
		;;
	*) return 1 ;;
	esac
	return 0
}

# reprice [--dry-run] — append the reconciliation lines described above. Prints one line per
# reconciled charge and a total; with --dry-run writes nothing.
reprice() {
	local dry="${1:-}" line sha ts booked attrib rule utc lines="" n=0 saved=0 lock tries=0
	now_epoch
	[ -f "$LEDGER" ] || {
		echo "reprice: no ledger — nothing to re-price."
		return 0
	}
	[ -r "$LEDGER" ] && [ -w "$LEDGER" ] || {
		echo "reprice: the ledger cannot be read or written: $LEDGER" >&2
		return 1
	}
	lock="$LEDGER_DIR/spend-ledger.lock"
	if [ "$dry" != --dry-run ]; then
		while ! mkdir "$lock" 2>/dev/null; do
			tries=$((tries + 1))
			[ "$tries" -lt 50 ] || {
				echo "reprice: the ledger is locked by another instance; try again." >&2
				return 1
			}
			sleep 0.1
		done
	fi
	utc="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
	while IFS= read -r line; do
		[ -n "$line" ] || continue
		jq -e 'type == "object" and (.ts | type) == "number" and (.cents | type) == "number"' <<<"$line" >/dev/null 2>&1 || continue
		ts="$(jq -r '.ts' <<<"$line")" booked="$(jq -r '.cents' <<<"$line")" rule="$(jq -r '.rule // ""' <<<"$line")"
		[ "$ts" -ge $((NOW - SPEND_WINDOW_SEC)) ] || continue
		[ "$rule" != C-REPRICE ] && [ "$booked" -gt 0 ] || continue
		sha="$(printf '%s' "$line" | shasum -a 256 | cut -c1-64)"
		grep -qF "\"ref\":\"$sha\"" "$LEDGER" && continue
		reprice_derive "$line" || continue
		# @mut reprice-only-lowers
		[ "$RP_NEW" -lt "$booked" ] || continue
		# the provider the ORIGINAL counts against today (window_cents' legacy attribution)
		attrib="$(jq -r 'if has("provider") then .provider
			elif (.rule // "" | test("^C-(BOX|HCLOUD|SELFHOST|NIGHTLY)$")) then "hetzner"
			elif (.rule == "C-RERUN" and ((.action // "") | test("(e2e|selfhost)-nightly"))) then "hetzner"
			else "" end' <<<"$line")"
		local why
		why="re-priced ${rule} EUR $(eur "$booked") -> EUR $(eur "$RP_NEW"): ${RP_WHY} (table ${HZ_PRICES_ASOF%% *})"
		if [ "$RP_PROV" = "$attrib" ] || [ "$RP_NEW" = 0 ]; then
			lines="$lines$(printf '{"ts":%s,"utc":"%s","cents":%s,"eur":"-%s","rule":"C-REPRICE","action":"%s","provider":"%s","ref":"%s","tool_use":""}' \
				"$ts" "$utc" "$((RP_NEW - booked))" "$(eur $((booked - RP_NEW)))" "$(json_str "$why")" "$(json_str "$attrib")" "$sha")"$'\n'
		else
			lines="$lines$(printf '{"ts":%s,"utc":"%s","cents":%s,"eur":"-%s","rule":"C-REPRICE","action":"%s","provider":"%s","ref":"%s","tool_use":""}' \
				"$ts" "$utc" "$((-booked))" "$(eur "$booked")" "$(json_str "$why (moved off $attrib)")" "$(json_str "$attrib")" "$sha")"$'\n'
			lines="$lines$(printf '{"ts":%s,"utc":"%s","cents":%s,"eur":"%s","rule":"C-REPRICE","action":"%s","provider":"%s","ref":"%s","tool_use":""}' \
				"$ts" "$utc" "$RP_NEW" "$(eur "$RP_NEW")" "$(json_str "$why (now on $RP_PROV)")" "$(json_str "$RP_PROV")" "$sha")"$'\n'
		fi
		echo "  $(date -u -r "$ts" +%Y-%m-%dT%H:%MZ 2>/dev/null || date -u -d "@$ts" +%Y-%m-%dT%H:%MZ)  $why"
		n=$((n + 1))
		saved=$((saved + booked - RP_NEW))
	done <"$LEDGER"
	if [ "$dry" = --dry-run ]; then
		echo "reprice (dry run): $n charge(s) would be re-priced, EUR $(eur "$saved") lower. Nothing written."
		return 0
	fi
	if [ -n "$lines" ] && ! printf '%s' "$lines" >>"$LEDGER" 2>/dev/null; then
		rmdir "$lock" 2>/dev/null
		echo "reprice: could not append to the ledger." >&2
		return 1
	fi
	rmdir "$lock" 2>/dev/null
	echo "reprice: $n charge(s) re-priced, EUR $(eur "$saved") lower (reconciliation lines appended; nothing rewritten)."
}

# ── status ─────────────────────────────────────────────────────────────────────────────────────
status() {
	now_epoch
	window_cents
	local budget=$((SPEND_BUDGET_EUR_7D * 100))
	echo "Spend ledger: $LEDGER"
	echo "Budget: EUR ${SPEND_BUDGET_EUR_7D} per rolling 7 days, of which Hetzner at most EUR $(eur "$HETZNER_WEEKLY_CAP_CENTS"); AWS and Azure run on credits (C-CREDIT, 0). Constants in hooks/guard-spend.sh."
	hz_nightly_cents floor 0; local _hf=$HZ_CENTS; hz_nightly_cents heavy 0
	echo "Hetzner e2e at list prices ($HZ_PRICES_ASOF): floor EUR $(eur "$_hf"), full bar EUR $(eur "$HZ_CENTS"); selfhost-nightly EUR $(eur "$C_SELFHOST_CENTS")."
	echo ""
	if [ -f "$LEDGER" ]; then
		awk -v since=$((NOW - SPEND_WINDOW_SEC)) -v now="$NOW" '
			{
				ts = $0; sub(/.*"ts":/, "", ts); sub(/[^0-9].*/, "", ts)
				if (ts + 0 < since) next
				utc = $0; sub(/.*"utc":"/, "", utc); sub(/".*/, "", utc)
				eur = $0; sub(/.*"eur":"/, "", eur); sub(/".*/, "", eur)
				rule = $0; sub(/.*"rule":"/, "", rule); sub(/".*/, "", rule)
				act = $0; sub(/.*"action":"/, "", act); sub(/","session".*/, "", act)
				left = int((ts + 604800 - now) / 3600)
				printf "  %s  EUR %7s  %-11s  %s   (leaves the window in %dh)\n", utc, eur, rule, act, left
				n++
			}
			END { if (n == 0) print "  (no charges in the window)" }' "$LEDGER"
	else
		echo "  (no ledger yet — nothing has been charged)"
	fi
	echo ""
	echo "Rolling 7-day total: EUR $(eur "$WINDOW_CENTS")   remaining: EUR $(eur $((budget > WINDOW_CENTS ? budget - WINDOW_CENTS : 0)))"
	echo "  booked EUR $(eur "$BOOKED_CENTS"), re-priced by EUR $(eur $((-REPRICED_DELTA))) (C-REPRICE lines; \`--reprice --dry-run\` previews any still to apply)"
	echo "Hetzner 7-day total: EUR $(eur "$HETZNER_CENTS")   remaining: EUR $(eur $((HETZNER_WEEKLY_CAP_CENTS > HETZNER_CENTS ? HETZNER_WEEKLY_CAP_CENTS - HETZNER_CENTS : 0)))"
	[ -f "$REAP_PLIST" ] && echo "Reap LaunchAgent: installed" || echo "Reap LaunchAgent: NOT installed — env:box is refused until pnpm env:timer"
}

# ── self-test ──────────────────────────────────────────────────────────────────────────────────
# Hermetic: a temp $HOME holds the ledger and (or not) the LaunchAgent plist. Counters live in
# THIS shell and the exit code is the test. `--mutation-test` disables each rule's call sites in
# turn (`refuse R-X` / `charge C-X` → `true`) and requires the self-test to fail for every one.
self_test() {
	local self="$1" tmp home pass=0 fail=0
	tmp="$(mktemp -d)"
	trap 'rm -rf "$tmp"' EXIT
	home="$tmp/home"
	mkdir -p "$home/Library/LaunchAgents" "$home/.alethia"
	: >"$home/Library/LaunchAgents/io.alethialabs.sandbox-reap.plist"
	local ledger="$home/.alethia/spend-ledger.jsonl"
	# A stub gh for `gh run rerun`: the run lookups below answer from a table, 106 fails.
	mkdir -p "$tmp/stub"
	cat >"$tmp/stub/gh" <<'STUB'
#!/usr/bin/env bash
case "$*" in
*actions/runs/101*) echo ".github/workflows/ci.yml pull_request" ;;
*actions/runs/102*) echo ".github/workflows/deploy-console.yml workflow_dispatch" ;;
*actions/runs/103*) echo ".github/workflows/e2e-ai-nightly.yml schedule" ;;
*actions/runs/104*) echo ".github/workflows/e2e-nightly.yml schedule" ;;
*actions/runs/105*) echo ".github/workflows/e2e-nightly.yml workflow_dispatch" ;;
*actions/runs/107*) echo ".github/workflows/not-in-the-table.yml push" ;;
*actions/runs/108*) echo ".github/workflows/infra-cp-aws.yml pull_request" ;;
*actions/runs/109*) echo ".github/workflows/infra-cp-aws.yml push" ;;
*actions/jobs/5551*) echo 104 ;;
*o/other/actions/runs/110*) echo ".github/workflows/e2e-ai-nightly.yml schedule" ;;
*actions/runs/110*) echo '{"message":"Not Found","status":"404"}'; echo 'gh: Not Found (HTTP 404)' >&2; exit 1 ;;
*actions/runs/111*) exit 0 ;;
*actions/runs/112*) echo ".github/workflows/byo-users-managed-mysql.yml workflow_dispatch" ;;
*actions/runs/113*) echo ".github/workflows/restore-drill.yml schedule" ;;
*actions/runs/114*) echo ".github/workflows/selfhost-nightly.yml schedule" ;;
*actions/runs/115*) echo ".github/workflows/oneclick-aws.yml workflow_dispatch" ;;
*actions/runs/116*) echo ".github/workflows/selfhost-stack-proof.yml workflow_dispatch" ;;
*actions/runs/117*) echo ".github/workflows/e2e-nightly.yml workflow_dispatch" ;;
*actions/runs/118*) echo ".github/workflows/oneclick-azure.yml workflow_dispatch" ;;
*actions/runs/119*) echo ".github/workflows/browser-agent-acceptance.yml workflow_dispatch" ;;
*actions/runs/120*) echo ".github/workflows/browser-agent-acceptance.yml workflow_dispatch" ;;
*actions/runs/121*) echo ".github/workflows/e2e-nightly.yml workflow_dispatch" ;;
*actions/runs/106*) echo '{"message":"Not Found","documentation_url":"x","status":"404"}'; echo 'gh: Not Found (HTTP 404)' >&2; exit 1 ;;
"run view 104 "*)
	printf '1\tsuccess\tResolve dimension\n5551\tfailure\tProvision + verify + teardown (real cloud) (hetzner)\n'
	printf '5552\tsuccess\tProvision + verify + teardown (real cloud) (aws)\n5553\tcancelled\tProvision + verify + teardown (real cloud) (gcp)\n'
	printf '9\tfailure\tNightly verdict rollup (5-cloud table + dedup issue)\n'
	;;
"run view 105 "*) printf '7001\tfailure\tProvision + verify + teardown (real cloud) (aws)\n' ;;
"run view 117 "*)
	printf '7101\tfailure\tProvision + verify + teardown (real cloud) (hetzner)\n7102\tfailure\tProvision + verify + teardown (real cloud) (azure)\n'
	;;
"run view 121 "*) printf '7201\tfailure\tProvision + verify + teardown (real cloud) (civo)\n' ;;
*) exit 1 ;;
esac
STUB
	chmod +x "$tmp/stub/gh"
	bad() {
		fail=$((fail + 1))
		echo "  ✗ $*"
		[ -z "${SELFTEST_FAILFAST:-}" ] || exit 1
	}
	run() { # <command> [env…]
		local cmd="$1" payload
		shift
		payload="$(jq -n --arg c "$cmd" --arg d "$tmp" '{tool_name:"Bash",cwd:$d,tool_input:{command:$c}}')"
		printf '%s' "$payload" | env PATH="$tmp/stub:$PATH" HOME="$home" HCLOUD_CONTEXT= HCLOUD_TOKEN= CLAUDE_PROJECT_DIR="$HOOK_ROOT" ALETHIA_APP_DIR= "$@" \
			bash "$self" >/dev/null 2>"$tmp/stderr"
		RC=$?
	}
	cents_in_ledger() { [ -f "$ledger" ] && awk '{c=$0; sub(/.*"cents":/,"",c); sub(/[^0-9].*/,"",c); s+=c} END{print s+0}' "$ledger" 2>/dev/null || echo 0; }
	# t <block|allow> <command> [env…] — and an allow must charge NOTHING
	t() {
		local want="$1" cmd="$2" got before after
		shift 2
		before="$(cents_in_ledger)"
		run "$cmd" "$@"
		after="$(cents_in_ledger)"
		case "$RC" in 0) got=allow ;; 2) got=block ;; *) got="crash(rc=$RC: $(head -c 200 "$tmp/stderr"))" ;; esac
		if [ "$got" != "$want" ]; then bad "want=$want got=$got : $cmd"; elif [ "$before" != "$after" ]; then
			bad "$cmd charged $((after - before)) cents; want 0"
		else pass=$((pass + 1)); fi
	}
	# c <cents> <command> [env…] — allowed, and charges exactly that much
	c() {
		local want="$1" cmd="$2" before after
		shift 2
		before="$(cents_in_ledger)"
		run "$cmd" "$@"
		after="$(cents_in_ledger)"
		if [ "$RC" = 0 ] && [ $((after - before)) = "$want" ]; then pass=$((pass + 1)); else
			bad "rc=$RC charged $((after - before)) want $want : $cmd"
		fi
		: >"$ledger"
	}

	# ── charges ──
	c 100 'pnpm env:box'
	c 100 'pnpm env:box --fresh'
	c 100 'bash scripts/env.sh box'
	c 47 'gh workflow run e2e-nightly.yml' # hetzner floor at list prices (was 50)
	c 0 'gh workflow run e2e-nightly.yml --ref dev -f provider=aws' # C-CREDIT (was 50)
	c 212 'gh workflow run e2e-nightly.yml -f full_bar=true' # hetzner heavy shape, 230 min (was 1550)
	# C-CREDIT: an explicit credit-funded provider is free; every other provider, and the default, is not.
	c 0 'gh workflow run e2e-nightly.yml --ref dev -f provider=azure -f full_bar=true'
	c 0 'gh workflow run e2e-nightly.yml -f provider=aws -f full_bar=true -f keyless_db=postgres'
	c 212 'gh workflow run e2e-nightly.yml -f provider=hetzner -f full_bar=true'
	c 1550 'gh workflow run e2e-nightly.yml -f provider=gcp -f full_bar=true'
	c 1550 'gh workflow run e2e-nightly.yml -f provider=alibaba -f full_bar=true'
	# civo (#10057): a floor leg at Civo list prices; a heavy input falls to the managed formula.
	c 20 'gh workflow run e2e-nightly.yml -f provider=civo'
	c 20 'gh workflow run e2e-nightly.yml --ref dev -f provider=civo -f dimension=floor'
	c 1550 'gh workflow run e2e-nightly.yml -f provider=civo -f full_bar=true'
	c 350 'gh workflow run e2e-nightly.yml -f provider=civo -f keyless_db=postgres'
	# …and free is not unrecorded: the 0-cent dispatch still writes its C-CREDIT line, so the ledger
	# shows every credit-funded run. A cents-only check cannot see a skipped charge at 0.
	: >"$ledger"
	run 'gh workflow run e2e-nightly.yml -f provider=azure'
	if [ "$RC" = 0 ] && grep -q '"cents":0,.*"rule":"C-CREDIT"' "$ledger"; then pass=$((pass + 1)); else
		bad "a credit-funded dispatch is allowed AND recorded as C-CREDIT at 0 (rc=$RC, ledger: $(head -c 200 "$ledger"))"
	fi
	: >"$ledger"
	c 212 'gh workflow run e2e-nightly.yml -f dimension=maxconfig'
	c 212 'gh workflow run e2e-nightly.yml -f full_bar=true -f dimension=full'
	c 212 'gh workflow run e2e-nightly.yml -f dimension=full -f full_bar=true'
	c 68 'gh workflow run e2e-nightly.yml --field keyless_db=postgres' # hetzner floor at the 350-min rider bound
	c 0 'gh workflow run e2e-nightly.yml --ref dev -f provider=aws -f keyless_db=postgres' # C-CREDIT (was 350)
	c 1850 'gh workflow run e2e-nightly.yml -f provider=gcp -f keyless_db=postgres -f full_bar=true'
	c 47 'gh workflow run e2e-nightly.yml -f keyless_db='
	c 198 'gh workflow run e2e-nightly.yml -f fabric_demo=true' # demo shape, rider bound
	c 97 'gh workflow run e2e-nightly.yml -f dimension=templates'
	c 144 'gh workflow run e2e-nightly.yml -f dimension=templates -f keyless_db=postgres'
	# golden (app #10779): its own hetzner shape — floor servers, 2 LBs, 100 GB volumes (was the 47 floor)
	c 56 'gh workflow run e2e-nightly.yml -f dimension=golden'
	c 56 'gh workflow run e2e-nightly.yml --ref dev -f provider=hetzner -f dimension=golden'
	c 81 'gh workflow run e2e-nightly.yml -f provider=hetzner -f dimension=golden -f keyless_db=postgres' # rider bound
	c 212 'gh workflow run e2e-nightly.yml -f dimension=golden -f full_bar=true' # a heavy input still takes the heavy shape
	c 0 'gh workflow run e2e-nightly.yml -f provider=aws -f dimension=golden' # C-CREDIT
	c 0 'gh workflow run e2e-nightly.yml -f provider=azure -f dimension=golden' # C-CREDIT
	# gcp: the app's golden preflight refuses it before anything is built, but the guard cannot see
	# that; it is priced as any no-heavy-input gcp dispatch today, the 50-cent managed-cloud floor.
	c 50 'gh workflow run e2e-nightly.yml -f provider=gcp -f dimension=golden'
	c 319 'gh workflow run e2e-nightly.yml -f full_bar=true -f fabric_demo=true -f secrets_xacct=true' # ONE heavy cluster, rider bound
	c 68 'gh workflow run e2e-nightly.yml -f secrets_xacct=true'
	# two heavy inputs on one provider: 0.50 + 2 × 15 = 30.50 — each input is priced, not just the first
	c 3050 'gh workflow run e2e-nightly.yml -f provider=gcp -f fabric_demo=true -f secrets_xacct=true'
	c 68 'gh workflow run "E2E Nightly (T2 · real cloud)" -f xacct_registry=true'
	c 10 'gh workflow run e2e-ai-nightly.yml'
	# the browser-agent acceptance: EUR 7 a run × runs (default 3), on the EUR 80 only
	c 2100 'gh workflow run browser-agent-acceptance.yml'
	c 2100 'gh workflow run browser-agent-acceptance.yml -f max_usd_per_run=15'
	c 3500 'gh workflow run browser-agent-acceptance.yml -f runs=5'
	c 700 'gh workflow run browser-agent-acceptance.yml --ref dev -f runs=1'
	c 2100 'gh workflow run browser-agent-acceptance.yml -f runs=$N' # unreadable: the default
	c 2200 'gh workflow run browser-agent-acceptance.yml --json'
	c 2200 'gh api -X POST repos/o/r/actions/workflows/browser-agent-acceptance.yml/dispatches -f ref=dev'
	c 2100 'gh run rerun 119'
	c 2100 'gh run rerun 120 --failed'
	c 2100 'gh workflow run browser-agent-acceptance.yml -f runs=0'
	c 2100 'gh workflow run browser-agent-acceptance.yml -f runs=100'
	c 2100 'gh workflow run browser-agent-acceptance.yml -f runs=many'
	c 7700 'gh workflow run browser-agent-acceptance.yml -f runs=11'
	t block 'gh workflow run browser-agent-acceptance.yml -f runs=99' # EUR 693, over the EUR 80
	# not Hetzner's: it is allowed with the Hetzner cap already full
	printf '{"ts":%s,"cents":4000,"rule":"C-NIGHTLY","action":"x","provider":"hetzner"}\n' "$(date +%s)" >"$ledger"
	run 'gh workflow run browser-agent-acceptance.yml'
	[ "$RC" = 0 ] && grep -q '"rule":"C-BROWSER-AGENT".*"provider":""' "$ledger" && pass=$((pass + 1)) ||
		bad "a browser-agent run is not counted against the Hetzner cap (rc=$RC): $(cat "$tmp/stderr")"
	: >"$ledger"
	c 200 'gh workflow run byo-users-managed-mysql.yml'
	c 200 'gh workflow run byo-users-managed-mysql.yml --ref feat/x'
	c 200 'gh workflow run "BYO users — managed MySQL (AWS)"'
	c 200 'gh run rerun 112'
	# the weekly restore drill: one spot instance, C-DRILL
	c 100 'gh workflow run restore-drill.yml'
	c 100 'gh workflow run restore-drill.yml --ref main'
	c 100 'gh run rerun 113'
	# the weekly self-host L3 install on Hetzner: two small VMs, C-SELFHOST
	c 81 'gh workflow run selfhost-nightly.yml'
	c 81 'gh workflow run selfhost-nightly.yml -f tag=v1.0.0-alpha.4'
	c 81 'gh run rerun 114'
	# the one-click templates and the direct-mode stack proof run on aws/azure only: C-CREDIT at 0
	# (ruling 2026-12-20), by dispatch, --json, raw api dispatch and rerun alike
	c 0 'gh workflow run oneclick-aws.yml'
	c 0 'gh workflow run oneclick-azure.yml --ref v1.0.0-rc.1'
	c 0 'gh workflow run selfhost-stack-proof.yml -f clouds=both'
	c 0 'gh run rerun 115'
	c 0 'gh run rerun 116 --failed'
	c 0 'gh run rerun 118'
	: >"$ledger"
	run 'gh workflow run oneclick-azure.yml'
	if [ "$RC" = 0 ] && grep -q '"cents":0,.*"rule":"C-CREDIT"' "$ledger"; then pass=$((pass + 1)); else
		bad "a one-click dispatch is allowed AND recorded as C-CREDIT at 0 (rc=$RC, ledger: $(head -c 200 "$ledger"))"
	fi
	: >"$ledger"
	# what the guard cannot price is charged C-UNKNOWN, never refused
	c 100 'gh workflow run not-in-the-table.yml'
	c 100 'gh workflow run 123456'
	c 100 'gh workflow run --ref dev'
	c 100 'gh --repo o/r workflow run not-a-workflow.yml'
	# --json inputs on stdin: the surcharge rides ON TOP of the workflow's own price
	c 147 'gh workflow run e2e-nightly.yml --json'
	c 110 'gh workflow run e2e-ai-nightly.yml --json'
	c 300 'gh workflow run byo-users-managed-mysql.yml --json'
	c 200 'gh workflow run restore-drill.yml --json'
	c 181 'gh workflow run selfhost-nightly.yml --json'
	c 0 'gh workflow run oneclick-azure.yml --json'
	c 312 'gh workflow run e2e-nightly.yml --json -f full_bar=true'
	# a raw gh api dispatch: the workflow's no-input price + C-UNKNOWN; free/prod stay free
	c 147 'gh api -X POST repos/o/r/actions/workflows/e2e-nightly.yml/dispatches -f ref=dev'
	c 110 'gh api -X POST repos/o/r/actions/workflows/e2e-ai-nightly.yml/dispatches -f ref=dev'
	c 300 'gh api -X POST repos/o/r/actions/workflows/byo-users-managed-mysql.yml/dispatches -f ref=dev'
	c 200 'gh api -X POST repos/o/r/actions/workflows/restore-drill.yml/dispatches -f ref=main'
	c 181 'gh api -X POST repos/o/r/actions/workflows/selfhost-nightly.yml/dispatches -f ref=dev'
	c 0 'gh api -X POST repos/o/r/actions/workflows/selfhost-stack-proof.yml/dispatches -f ref=dev'
	c 100 'gh api -X POST repos/o/r/actions/workflows/not-in-the-table.yml/dispatches -f ref=dev'
	c 100 'gh api -X POST /repos/o/r/actions/workflows/123456/dispatches -f ref=dev'
	# expensive cloud creates: C-CLOUDCREATE each
	c 0 'aws ec2 run-instances --image-id ami-1'
	c 0 'aws --region eu-central-1 rds create-db-instance --db-instance-identifier x'
	c 0 'aws rds create-db-cluster --db-cluster-identifier x'
	c 0 'aws ec2 create-nat-gateway --subnet-id s'
	c 0 'aws eks create-cluster --name c'
	c 0 'aws --profile p eks create-nodegroup --cluster-name c'
	c 0 'aws elasticache create-replication-group --replication-group-id r'
	c 0 'aws opensearch create-domain --domain-name d'
	c 500 'gcloud compute instances create vm-1'
	c 500 'gcloud container clusters create c --zone z'
	c 500 'gcloud beta container clusters create c'
	c 500 'gcloud --project p sql instances create db'
	c 0 'az vm create -n x -g rg'
	c 0 'az aks create -n x -g rg'
	c 0 'az postgres flexible-server create -n x -g rg'
	c 0 'az mysql flexible-server create -n x -g rg'
	c 0 'az redis create -n x -g rg'
	c 500 'aliyun ecs RunInstances --ImageId x'
	c 500 'aliyun cs CreateKubernetesCluster --body x'
	c 500 'aliyun rds CreateDBInstance --Engine MySQL'
	c 500 'aws ec2 run-instances --image-id a && gcloud compute instances create vm-1'
	# aws/az creates are credit-funded, but still RECORDED at 0
	: >"$ledger"
	run 'az vm create -n x -g rg'
	if [ "$RC" = 0 ] && grep -q '"cents":0,.*"rule":"C-CREDIT".*"provider":"azure"' "$ledger"; then pass=$((pass + 1)); else
		bad "an az create is allowed AND recorded as C-CREDIT for azure (rc=$RC, ledger: $(head -c 300 "$ledger"))"
	fi
	: >"$ledger"
	c 1500 'bash scripts/e2e/keyless-db-e2e.sh'
	c 319 './scripts/e2e/provisioning-e2e.sh --provider hetzner'
	c 100 'hcloud --context alethia-e2e server create --name x --type cx22' # retired type: the flat fallback
	c 28 'hcloud --context alethia-e2e server create --name x --type cx23'
	c 93 'hcloud --context alethia-e2e server create --name x --type=cpx22'
	c 167 'hcloud --context alethia-sandbox server create --type cpx32 --name x'
	c 35 'hcloud --context alethia-e2e load-balancer create --name lb --type lb11 --location nbg1'
	c 69 'hcloud --context alethia-e2e volume create --name v --size 10'
	c 60 'hcloud --context alethia-e2e primary-ip create --type ipv4 --name ip'
	c 360 'hcloud --context alethia-e2e floating-ip create --type ipv4 --home-location nbg1'
	# metadata buys nothing: free (re-priced 2026-12-22; an ssh-key create was charged EUR 1.00)
	c 0 'hcloud --context alethia-e2e ssh-key create --name k --public-key-from-file k.pub'
	c 0 'hcloud --context alethia-e2e firewall create --name fw'
	c 0 'hcloud --context alethia-sandbox network create --name n --ip-range 10.0.0.0/16'
	c 0 'hcloud --context alethia-e2e placement-group create --name pg --type spread'
	c 0 'hcloud --context alethia-e2e server add-label x a=b'
	c 0 'hcloud --context alethia-e2e firewall add-rule fw --direction in --protocol tcp --port 22 --source-ips 1.2.3.4/32'
	c 100 'HCLOUD_CONTEXT=alethia-sandbox hcloud server create --name x'
	c 169 'pnpm env:box && hcloud --context alethia-e2e volume create --name v --size 10'
	# any spelling that runs the script is charged, and checked for the reaper
	c 100 '/opt/homebrew/bin/pnpm env:box'
	c 100 'npx pnpm env:box'
	c 100 'corepack pnpm env:box'
	c 100 'bash /Users/x/work/app/scripts/env.sh box'
	# …and from where it lives since #8567: the harness copy, directly or through the public shim
	c 100 'bash ../harness/scripts/env.sh box'
	c 100 'bash scripts/harness.sh env:box'
	c 100 'bash scripts/harness.sh env:box --fresh'
	c 0 'bash scripts/harness.sh env:status'
	# boolean inputs are case-insensitive
	c 212 'gh workflow run e2e-nightly.yml -f full_bar=TRUE'
	# gh's global flags before the subcommand (B1)
	c 212 'gh -R alethialabs-io/alethialabs workflow run e2e-nightly.yml -f full_bar=true'
	c 47 'gh --repo=o/r workflow run e2e-nightly.yml'
	# A wrapper command in front is priced exactly like the bare command (#56: `timeout 60 gh
	# workflow run …` dispatched a run and appended NO ledger line). Every spelling below must charge
	# what the bare hetzner full bar charges — in every segment of a chain, not only the first.
	local _w _bare='gh workflow run e2e-nightly.yml --ref dev -f provider=hetzner -f full_bar=true'
	c 212 "$_bare"
	for _w in 'timeout 60' 'timeout 1.5m' 'timeout -s KILL 60' 'timeout --signal=TERM -k 5 60' \
		'timeout --preserve-status --foreground -v 60' 'timeout $T' 'gtimeout 60' \
		'nice' 'nice -n 10' 'nice -n10' 'nice -10' 'nice --adjustment=5' 'nohup' 'command' 'command --' \
		'env' 'env FOO=bar' 'env -i FOO=bar BAZ=1' 'env -u GH_TOKEN' 'env -- FOO=1' 'time' 'time -p' \
		'caffeinate' 'caffeinate -i' 'caffeinate -dims' 'caffeinate -t 600' 'caffeinate -it 600' \
		'stdbuf -oL' 'stdbuf -o L' 'FOO=bar' 'A=1 B="x y"' 'sudo -E' 'sudo -u bob' 'exec' \
		'nohup timeout 60' 'FOO=1 env BAR=2 nice -n 5 timeout -k 5 60 caffeinate -i command'; do
		c 212 "$_w $_bare"
		c 212 "cd /tmp && $_w $_bare"
		c 212 "true; $_w $_bare 2>&1 | tail -3"
	done
	# …and a credit-funded dispatch behind one is still RECORDED, at 0 (the issue's own command)
	: >"$ledger"
	run 'timeout 60 gh workflow run e2e-nightly.yml --ref dev -f provider=azure -f full_bar=true'
	if [ "$RC" = 0 ] && grep -q '"cents":0,.*"rule":"C-CREDIT"' "$ledger"; then pass=$((pass + 1)); else
		bad "timeout 60 + a credit-funded dispatch is allowed AND recorded as C-CREDIT (rc=$RC, ledger: $(head -c 200 "$ledger"))"
	fi
	: >"$ledger"
	# a lookup runs nothing, and a wrapper with no program after it is not a command
	c 0 'command -v gh'
	c 0 'timeout 60'
	# gh run rerun is priced from the run it reruns
	c 118 'gh run rerun 104 --failed' # hetzner 68 (scheduled: floor at the rider bound) + gcp 50
	c 118 'gh run rerun 104' # hetzner + gcp; the aws job is credit-funded
	c 0 'gh run rerun 104 --job 5552'
	c 68 'gh run rerun --job 5551'
	# a dispatched run's hetzner job is priced, its azure job is not
	c 319 'gh run rerun 117 --failed' # dispatched: hetzner heavy at the rider bound
	# a redirection is the shell's, never the run id (#7281)
	c 68 'gh run rerun --job 5551 2>&1 | tail -2'
	c 200 'gh run rerun 112 2>&1'
	c 200 'gh run rerun 112 > /tmp/out.log 2>&1'
	c 200 'gh run rerun 112 &>/tmp/out.log'
	c 0 'gh run rerun 105 --failed' # its one failed job is aws: C-CREDIT
	c 20 'gh run rerun 121 --failed' # a dispatched civo leg is the floor (#10057), not the 1550 managed bound
	c 10 'gh run rerun 103'
	c 0 'gh run rerun 101'
	# a production workflow's rerun is free, whatever event started it
	t allow 'gh run rerun 102'
	t allow 'gh run rerun 108 --failed'
	t allow 'gh run rerun 109'
	t block 'gh run rerun "$rid" --failed'
	grep -q 'not a literal number' "$tmp/stderr" && pass=$((pass + 1)) || bad "a variable run id is named as such"
	t block 'gh run rerun 106'
	grep -q 'could not look up run 106' "$tmp/stderr" && pass=$((pass + 1)) || bad "a failed run lookup is refused by name: $(cat "$tmp/stderr")"
	grep -q 'HTTP 404' "$tmp/stderr" && pass=$((pass + 1)) || bad "the lookup failure reports gh's HTTP error: $(cat "$tmp/stderr")"
	grep -q '"message"' "$tmp/stderr" && bad "the HTTP error body must not be read as data: $(cat "$tmp/stderr")" || pass=$((pass + 1))
	# -R/--repo in EITHER position: the run is looked up in the repository named
	t block 'gh run rerun 111'
	grep -q 'offline, or not a run in' "$tmp/stderr" && pass=$((pass + 1)) || bad "an empty lookup answer is refused: $(cat "$tmp/stderr")"
	c 10 'gh run rerun -R o/other 110'
	c 10 'gh run rerun 110 -R o/other'
	c 10 'gh run rerun 110 --repo=o/other'
	c 10 'gh -R o/other run rerun 110'
	t block 'gh run rerun 110'
	grep -q 'HTTP 404' "$tmp/stderr" && pass=$((pass + 1)) || bad "a run absent from the cwd repo is a lookup failure: $(cat "$tmp/stderr")"
	# a rerun of a workflow not in the table is charged C-UNKNOWN
	c 100 'gh run rerun 107'
	t block 'gh run rerun'
	grep -q 'rerun <no id>' "$tmp/stderr" && pass=$((pass + 1)) || bad "a rerun with no id is refused by name: $(cat "$tmp/stderr")"
	t block 'gh run rerun --failed'
	# cli_demo_grid reaches four providers, of which aws and azure are credit-funded: priced on
	# hetzner (its floor-shaped cli-demo leg, 0.47) and gcp (0.50 + 15) only = 15.97
	c 1597 'gh workflow run e2e-nightly.yml -f dimension=cli-demo -f cli_demo_grid=true'
	# a second heavy input: hetzner's leg is still the floor shape (at the rider bound), gcp 0.50 + 2 × 15
	c 3118 'gh workflow run e2e-nightly.yml -f dimension=cli-demo -f cli_demo_grid=true -f fabric_demo=true'
	# a Hetzner charge that crosses the cap is refused by the Hetzner cap, naming the sum
	printf '{"ts":%s,"cents":3900,"rule":"C-NIGHTLY","action":"x","provider":"hetzner"}\n' "$(date +%s)" >"$ledger"
	t block 'gh workflow run e2e-nightly.yml -f provider=hetzner -f full_bar=true'
	grep -q 'R-HETZNER' "$tmp/stderr" && grep -q 'EUR 39.00 + EUR 2.12 = EUR 41.12' "$tmp/stderr" && pass=$((pass + 1)) ||
		bad "a hetzner charge over the Hetzner cap is refused by the Hetzner cap: $(cat "$tmp/stderr")"

	# ── the budget: a rolling window, and only the window ──
	now="$(date +%s)"
	printf '{"ts":%s,"cents":7950}\n{"ts":%s,"cents":5000}\n' "$now" $((now - 8 * 86400)) >"$ledger"
	t block 'pnpm env:box'
	grep -q 'EUR 79.50 + EUR 1.00 = EUR 80.50' "$tmp/stderr" && pass=$((pass + 1)) || bad "the refusal names the total and the budget: $(cat "$tmp/stderr")"
	run 'gh workflow run e2e-ai-nightly.yml'
	[ "$RC" = 0 ] && [ "$(cents_in_ledger)" = 12960 ] && pass=$((pass + 1)) || bad "a charge inside the budget is allowed and appended (rc=$RC, ledger=$(cents_in_ledger))"
	printf '{"ts":%s,"cents":7990}\n' "$now" >"$ledger"
	run 'gh workflow run e2e-ai-nightly.yml'
	[ "$RC" = 0 ] && pass=$((pass + 1)) || bad "exactly reaching the budget is allowed"
	: >"$ledger"

	# ── the Hetzner sub-budget: EUR 40 a rolling week, inside the EUR 80 (ruling 2026-12-31) ──
	now="$(date +%s)"
	: >"$ledger"
	run 'gh workflow run e2e-nightly.yml -f provider=hetzner -f full_bar=true'
	[ "$RC" = 0 ] && jq -se 'length == 1 and .[0].provider == "hetzner" and .[0].cents == 212' "$ledger" >/dev/null 2>&1 &&
		pass=$((pass + 1)) || bad "a hetzner full bar is allowed and its line carries provider=hetzner (rc=$RC): $(cat "$ledger")"
	# at list prices EIGHTEEN full bars fit in the EUR 40 (18 × 2.12 = 38.16), and the nineteenth does not
	for _i in $(seq 2 18); do run 'gh workflow run e2e-nightly.yml -f provider=hetzner -f full_bar=true'; done
	[ "$RC" = 0 ] && [ "$(cents_in_ledger)" = 3816 ] && pass=$((pass + 1)) || bad "eighteen hetzner full bars fit the Hetzner cap (rc=$RC, ledger=$(cents_in_ledger)): $(cat "$tmp/stderr")"
	t block 'gh workflow run e2e-nightly.yml -f provider=hetzner -f full_bar=true'
	grep -q 'R-HETZNER' "$tmp/stderr" && grep -q 'EUR 38.16 + EUR 2.12 = EUR 40.28, over the Hetzner cap of EUR 40.00' "$tmp/stderr" &&
		pass=$((pass + 1)) || bad "a nineteenth hetzner full bar in 7 days is refused by the Hetzner cap: $(cat "$tmp/stderr")"
	t block 'gh workflow run e2e-nightly.yml -f full_bar=true' # no provider = hetzner
	# the cap is Hetzner's alone: a gcp run and a credit-funded run in the same week are not refused by it
	run 'gh workflow run e2e-nightly.yml -f provider=gcp -f full_bar=true'
	[ "$RC" = 0 ] && pass=$((pass + 1)) || bad "a gcp full bar is not refused by the Hetzner cap: $(cat "$tmp/stderr")"
	t allow 'gh workflow run e2e-nightly.yml -f provider=azure -f full_bar=true'
	t allow 'gh workflow run e2e-nightly.yml -f provider=aws -f full_bar=true'
	# the cap is the sum: 37.50 + 1 + 1 = 39.50 fits, the next box (40.50) does not
	printf '{"ts":%s,"cents":3750,"rule":"C-NIGHTLY","action":"x","provider":"hetzner"}\n' "$now" >"$ledger"
	run 'pnpm env:box'
	[ "$RC" = 0 ] && pass=$((pass + 1)) || bad "a box inside the Hetzner cap is allowed"
	run 'hcloud --context alethia-e2e server create --name x'
	[ "$RC" = 0 ] && pass=$((pass + 1)) || bad "an hcloud create inside the Hetzner cap is allowed: $(cat "$tmp/stderr")"
	t block 'pnpm env:box'
	t block 'gh workflow run selfhost-nightly.yml'
	# a line with provider "" or another cloud is not Hetzner's, whatever its rule
	printf '{"ts":%s,"cents":1550,"rule":"C-NIGHTLY","action":"x","provider":"gcp"}\n{"ts":%s,"cents":1550,"rule":"C-BOX","action":"x","provider":""}\n' "$now" "$now" >"$ledger"
	c 212 'gh workflow run e2e-nightly.yml -f provider=hetzner -f full_bar=true'
	# a line from before the provider field is attributed from its rule: an old nightly counts as Hetzner
	printf '{"ts":%s,"utc":"x","cents":3900,"eur":"39.00","rule":"C-NIGHTLY","action":"gh workflow run e2e-nightly.yml (floor + 1 heavy + 0 keyless × 1 provider(s): full_bar)"}\n' "$now" >"$ledger"
	t block 'gh workflow run e2e-nightly.yml -f provider=hetzner -f full_bar=true'
	grep -q 'R-HETZNER' "$tmp/stderr" && pass=$((pass + 1)) || bad "a legacy C-NIGHTLY line counts toward the Hetzner cap: $(cat "$tmp/stderr")"
	# …and an old one-click line does not
	printf '{"ts":%s,"utc":"x","cents":1550,"eur":"15.50","rule":"C-ONECLICK","action":"gh workflow run oneclick-aws.yml"}\n' "$now" >"$ledger"
	c 212 'gh workflow run e2e-nightly.yml -f provider=hetzner -f full_bar=true'
	# outside the 7-day window a Hetzner charge no longer counts
	printf '{"ts":%s,"cents":1550,"rule":"C-NIGHTLY","provider":"hetzner"}\n' $((now - 8 * 86400)) >"$ledger"
	c 212 'gh workflow run e2e-nightly.yml -f provider=hetzner -f full_bar=true'
	: >"$ledger"

	# ── hard refusals ──
	t block 'npx pnpm env:timer off'
	t block 'gh workflow run e2e-nightly.yml -f provider=alibaba -f alibaba_allow_prepaid=true'
	t block 'gh workflow run e2e-nightly.yml -f provider=azure -f azure_redis_allow_known_bad=true'
	t block 'hcloud server create --name x'
	t block 'hcloud --context tovr-prod server create --name x'
	t allow 'hcloud --context alethia-console-prod firewall add-rule fw'
	t block 'hcloud --context alethia-e2e server create --name x' HCLOUD_TOKEN=abc
	t block 'pnpm env:timer off'
	t block 'bash scripts/env.sh timer off'
	t block 'bash ../harness/scripts/env.sh timer off'
	t block 'bash scripts/harness.sh env:timer off'
	t block 'ALETHIA_REAP_AFTER_MIN=100000 pnpm env:timer'
	t block 'export ALETHIA_REAP_AFTER_MIN=9999'
	t block "sed -i '' 's/ALETHIA_REAP_AFTER_MIN:-90/ALETHIA_REAP_AFTER_MIN:-900/' scripts/env.sh"
	t block 'launchctl bootout gui/501 ~/Library/LaunchAgents/io.alethialabs.sandbox-reap.plist'
	t block 'rm ~/Library/LaunchAgents/io.alethialabs.sandbox-reap.plist'
	t block 'rm ~/.alethia/spend-ledger.jsonl'
	t block 'rm -rf ~/.alethia'
	t block ': > ~/.alethia/spend-ledger.jsonl'
	t block 'echo "{}" > ~/.alethia/spend-ledger.jsonl'
	t block "sed -i '' '1d' ~/.alethia/spend-ledger.jsonl"
	t block 'cat x.plist > ~/Library/LaunchAgents/io.alethialabs.sandbox-reap.plist'
	t block 'plutil -replace StartInterval -integer 99999 ~/Library/LaunchAgents/io.alethialabs.sandbox-reap.plist'
	rm -f "$home/Library/LaunchAgents/io.alethialabs.sandbox-reap.plist"
	t block 'pnpm env:box'
	grep -q 'sandbox-reap.plist is missing' "$tmp/stderr" && pass=$((pass + 1)) || bad "the no-reaper refusal says why"
	: >"$home/Library/LaunchAgents/io.alethialabs.sandbox-reap.plist"

	# ── free, and allowed ──
	# production workflows dispatch free (the maintainer's 2026-11-22 ruling), every spelling
	t allow 'gh workflow run deploy-console.yml'
	t allow 'gh --repo alethialabs-io/alethialabs workflow run deploy-console.yml'
	t allow 'gh workflow run deploy-fleet-aws.yml -f x=y'
	t allow 'gh workflow run release-cli.yml'
	t allow 'gh workflow run infra-cp-hetzner.yml'
	t allow 'gh workflow run backup-box-setup.yml -f mode=apply'
	t allow 'gh workflow run "Deploy Console"'
	t allow 'gh workflow run deploy-console.yml --json'
	t allow 'gh api -X POST repos/o/r/actions/workflows/deploy-console.yml/dispatches -f ref=main'
	t allow 'gh -R o/r api -X POST repos/o/r/actions/workflows/deploy-console.yml/dispatches -f ref=main'
	t allow 'gh api -X POST repos/o/r/actions/workflows/ci.yml/dispatches -f ref=dev'
	# repository variables are not spend
	t allow 'gh variable set E2E_FABRIC_DEMO --body 1'
	t allow 'gh -R o/r variable set E2E_FABRIC_DEMO --body 1'
	t allow 'gh variable delete E2E_KEYLESS_DB'
	t allow 'gh variable set INFRA_CP_AWS_APPLY -b true'
	t allow 'gh variable set -f vars.env'
	t allow 'gh api -X PATCH repos/o/r/actions/variables/E2E_FABRIC_DEMO -f value=1'
	# cloud writes that are not an expensive create are free
	t allow 'aws s3 cp ./f s3://bucket/f'
	t allow 'aws iam put-role-policy --role-name x'
	t allow 'aws ec2 terminate-instances --instance-ids i-1'
	t allow 'aws ec2 create-tags --resources i-1 --tags Key=a,Value=b'
	t allow 'aws rds describe-db-instances'
	t allow 'gcloud container clusters resize c --num-nodes 9'
	t allow 'gcloud compute frobnicate x'
	t allow 'gcloud compute instances delete vm-1'
	t allow 'az vm delete -n x -g rg'
	t allow 'az group create -n rg -l westeurope'
	t allow 'aliyun ecs DeleteInstance --InstanceId x'
	t allow 'aliyun vpc CreateVpc'
	# stripe live mode and vercel production are not this guard's (guard-secrets.sh owns live keys)
	t allow 'stripe charges create --amount 100 --live'
	t allow 'vercel deploy --prod'
	t allow 'npx vercel --prod'
	t allow 'vercel deploy --target production'
	t allow 'vercel promote https://x.vercel.app'
	t allow 'gh workflow run release-gate.yml -f legs=hero'
	t allow 'gh workflow run ci.yml --ref feat/x'
	t allow 'gh workflow run e2e-orphan-reaper.yml'
	t allow 'gh run rerun 101 --failed'
	t allow 'gh run cancel 123'
	t allow 'gh workflow list'
	t allow 'gh variable list'
	t allow 'gh variable set SOME_OTHER_VAR --body x'
	t allow 'gh api repos/o/r/actions/variables/E2E_FABRIC_DEMO'
	t allow 'pnpm env:up'
	t allow 'pnpm env:push --watch'
	t allow 'pnpm env:logs'
	t allow 'pnpm env:status'
	t allow 'pnpm env:down'
	t allow 'pnpm env:reap --now'
	t allow 'pnpm env:timer'
	t allow 'pnpm env:timer status'
	t allow 'hcloud server list'
	t allow 'hcloud --context alethia-e2e server describe x'
	t allow 'hcloud --context alethia-console-prod server reboot alethia-cp'
	t allow 'hcloud --context alethia-console-prod firewall add-rule alethia-cp --direction in --protocol tcp --port 22 --source-ips 1.2.3.4/32'
	t block 'hcloud --context alethia-console-prod server delete alethia-cp'
	t block 'hcloud --context alethia-console-prod server create --name x'
	t allow 'hcloud context list'
	t allow 'hcloud --context alethia-e2e server delete x'
	t allow 'aws ec2 describe-instances'
	t allow 'aws secretsmanager get-secret-value --secret-id x'
	t allow 'aws sts get-caller-identity'
	t allow 'aws s3 ls s3://bucket'
	t allow 'aws s3 cp s3://bucket/f ./f'
	t allow 'aws eks update-kubeconfig --name c'
	t allow 'gcloud compute instances list'
	t allow 'gcloud container clusters get-credentials c --zone z'
	t allow 'gcloud config set project x'
	t allow 'az account show'
	t allow 'az group list'
	t allow 'aliyun ecs DescribeInstances'
	t allow 'stripe listen --forward-to localhost:3000'
	t allow 'stripe charges list'
	t allow 'vercel deploy'
	t allow 'vercel ls'
	t allow 'grep -rn sk_live_ apps/'
	t allow 'grep -n ALETHIA_REAP_AFTER_MIN scripts/env.sh'
	t allow 'cat ~/.alethia/spend-ledger.jsonl'
	t allow 'launchctl list io.alethialabs.sandbox-reap'
	t allow 'echo "gh workflow run deploy-console.yml"'
	t allow 'git status'
	t allow 'pnpm build'
	t allow 'scripts/e2e/provisioning-cleanup.sh'
	# Text that NAMES a priced or refused action is not the action, and is never charged.
	t allow 'git commit -m "harness: pnpm env:box is charged EUR 1; ALETHIA_REAP_AFTER_MIN is guarded"'
	t allow 'gh pr create --title "spend" --body "refuses pnpm env:timer off and edits of io.alethialabs.sandbox-reap"'
	t allow 'git commit -m "never paste sk_live_ keys; the ledger lives at ~/.alethia/spend-ledger.jsonl"'
	t allow 'gh pr view 12 --json body -q .body | grep -n "scripts/e2e/keyless-db-e2e.sh"'
	# heredoc bodies are data unless a shell consumes them; a multi-line quoted body is one segment
	t allow "python3 - <<'EOF'
cfg = ['pnpm env:timer off', 'gh workflow run deploy-console.yml']
EOF"
	t block "bash <<'EOF'
pnpm env:timer off
EOF"
	t allow 'gh issue comment 1 --body "Notes:
hcloud server delete box ran in the e2e project.
gh workflow run deploy-console.yml is the maintainer'"'"'s."'
	c 100 "cat > /tmp/x.md <<EOF
data
EOF
pnpm env:box"

	# ── REPRICING: reconciliation lines under the current table, never a rewrite (2026-12-22) ──
	now="$(date +%s)"
	{
		printf '{"ts":%s,"cents":1550,"rule":"C-NIGHTLY","action":"gh workflow run e2e-nightly.yml (floor + 1 heavy + 0 keyless × 1 provider(s): full_bar)"}\n' "$now"
		printf '{"ts":%s,"cents":50,"rule":"C-NIGHTLY","action":"gh workflow run e2e-nightly.yml (floor + 0 heavy + 0 keyless × 1 provider(s): none)"}\n' "$now"
		printf '{"ts":%s,"cents":100,"rule":"C-HCLOUD","action":"hcloud --context alethia-e2e ssh-key create"}\n' "$now"
		printf '{"ts":%s,"cents":100,"rule":"C-HCLOUD","action":"hcloud --context alethia-e2e server create"}\n' "$now"
		printf '{"ts":%s,"cents":1550,"rule":"C-RERUN","action":"gh run rerun 105 (e2e-nightly, 1 Provision job(s), workflow_dispatch run)"}\n' "$now"
		printf '{"ts":%s,"cents":3100,"rule":"C-RERUN","action":"gh run rerun 117 (e2e-nightly, 2 Provision job(s), workflow_dispatch run)"}\n' "$now"
		printf '{"ts":%s,"cents":100,"rule":"C-UNKNOWN","action":"gh workflow run prod-readonly-query.yml (not in guard-spend.sh'"'"'s workflow table)","provider":""}\n' "$now"
		printf '{"ts":%s,"cents":1550,"rule":"C-NIGHTLY","action":"gh workflow run e2e-nightly.yml (floor + 1 heavy + 0 keyless × 1 provider(s): full_bar)"}\n' $((now - 8 * 86400))
		printf '{"ts":%s,"cents":1550,"rule":"C-NIGHTLY","action":"gh workflow run e2e-nightly.yml (provider=gcp: floor + 1 heavy + 0 keyless: full_bar)","provider":"gcp"}\n' "$now"
		printf '{"ts":%s,"cents":50,"rule":"C-SELFHOST","action":"gh workflow run selfhost-nightly.yml"}\n' "$now"
	} >"$ledger"
	local _orig
	_orig="$(cat "$ledger")"
	rp() { env PATH="$tmp/stub:$PATH" HOME="$home" bash "$self" --reprice "$@" >"$tmp/stdout" 2>"$tmp/stderr"; }
	rp --dry-run
	[ "$(cat "$ledger")" = "$_orig" ] && grep -q '5 charge(s) would be re-priced' "$tmp/stdout" && pass=$((pass + 1)) ||
		bad "reprice --dry-run writes nothing and counts 5: $(cat "$tmp/stdout" "$tmp/stderr")"
	rp
	# append-only: every original line is still there, byte for byte, in order
	[ "$(head -n 10 "$ledger")" = "$_orig" ] && pass=$((pass + 1)) || bad "reprice rewrote an original ledger line"
	# hetzner: full bar 2.12 (was 15.50) + floor 0.50 (ambiguous: kept) + ssh-key 0 + untyped server 1.00 (kept)
	# + the aws-only rerun 0 + the hetzner+azure rerun 3.19 + selfhost 0.50 (only lowers: kept) = 7.31
	run 'git status'
	local _st
	_st="$(env HOME="$home" bash "$self" --status 2>&1)"
	grep -q 'Hetzner 7-day total: EUR 7.31' <<<"$_st" && pass=$((pass + 1)) || bad "re-priced Hetzner total is 7.31: $_st"
	# total: 7.31 + prod-readonly-query 0 + gcp 15.50 (not re-priced) = 22.81; booked 81.50
	grep -q 'Rolling 7-day total: EUR 22.81' <<<"$_st" && grep -q 'booked EUR 81.50, re-priced by EUR 58.69' <<<"$_st" &&
		pass=$((pass + 1)) || bad "status shows the re-priced total and the booked one: $_st"
	# each reconciliation line carries the ORIGINAL ts (it leaves the window with its charge) and a ref
	jq -se --argjson now "$now" '[.[] | select(.rule == "C-REPRICE")] | length == 5 and all(.ts == $now and (.ref | test("^[0-9a-f]{64}$")) and .cents < 0)' "$ledger" >/dev/null 2>&1 &&
		pass=$((pass + 1)) || bad "five C-REPRICE lines, each negative, at the original ts, with a sha256 ref: $(grep C-REPRICE "$ledger")"
	# idempotent
	rp
	[ "$(grep -c C-REPRICE "$ledger")" = 5 ] && grep -q '0 charge(s) re-priced' "$tmp/stdout" && pass=$((pass + 1)) ||
		bad "a second reprice appends nothing: $(cat "$tmp/stdout")"
	# and the guard reads the reconciled ledger: a hetzner full bar now fits (7.31 + 2.12 <= 40)
	c 212 'gh workflow run e2e-nightly.yml -f provider=hetzner -f full_bar=true'
	# a reconciliation line older than the window drops out with the charge it offsets
	printf '{"ts":%s,"cents":1550,"rule":"C-NIGHTLY","provider":"hetzner","action":"x"}\n{"ts":%s,"cents":-1338,"rule":"C-REPRICE","provider":"hetzner","ref":"x","action":"y"}\n' $((now - 8 * 86400)) $((now - 8 * 86400)) >"$ledger"
	_st="$(env HOME="$home" bash "$self" --status 2>&1)"
	grep -q 'Hetzner 7-day total: EUR 0.00' <<<"$_st" && grep -q 'Rolling 7-day total: EUR 0.00' <<<"$_st" && pass=$((pass + 1)) ||
		bad "an aged-out charge and its reconciliation leave together: $_st"
	: >"$ledger"

	# ── the workflow table covers the repo, in both directions ──
	local wf f cls
	for wf in "$HOOK_ROOT"/.github/workflows/*.yml; do
		f="${wf##*/}"
		cls="$(wf_class "$f")"
		[ "$cls" != unknown ] && pass=$((pass + 1)) || bad "the workflow $f is not in wf_class() (a rerun can reach any workflow)"
	done
	for f in $(sed -n '/^wf_class() {/,/^}/p' "$self" | grep -oE '[a-z0-9-]+\.yml' | sort -u); do
		case " $OPS_REPO_WORKFLOWS " in
		*" $f "*)
			[ ! -f "$HOOK_ROOT/.github/workflows/$f" ] && pass=$((pass + 1)) ||
				bad "$f is in OPS_REPO_WORKFLOWS but exists here again; drop it from that list"
			continue
			;;
		esac
		case " $PLANNED_WORKFLOWS " in
		*" $f "*) pass=$((pass + 1)) ;;
		*) [ -f "$HOOK_ROOT/.github/workflows/$f" ] && pass=$((pass + 1)) || bad "wf_class() names $f, which does not exist" ;;
		esac
	done

	# ── B3: the ledger fails CLOSED for a charge ──
	now="$(date +%s)"
	printf '{"ts":%s,"cents":7950}\n' "$now" >"$ledger"
	chmod 000 "$ledger"
	t block 'pnpm env:box'
	grep -q 'cannot be written' "$tmp/stderr" && pass=$((pass + 1)) || bad "an unwritable ledger is named: $(cat "$tmp/stderr")"
	chmod 200 "$ledger"
	t block 'pnpm env:box'
	grep -q 'cannot be read or holds a line that does not parse' "$tmp/stderr" && pass=$((pass + 1)) || bad "an unreadable ledger is named: $(cat "$tmp/stderr")"
	chmod 600 "$ledger"
	printf 'this is not a ledger line\n' >>"$ledger"
	t block 'pnpm env:box'
	grep -q 'does not parse' "$tmp/stderr" && pass=$((pass + 1)) || bad "a corrupt line is refused: $(cat "$tmp/stderr")"
	t allow 'git status'
	t allow 'pnpm env:up'
	rm -f "$ledger"
	# the append fails (the path behind a dangling link cannot be created — the shape of a full disk)
	ln -s "$tmp/no-such-dir/ledger" "$ledger"
	t block 'pnpm env:box'
	grep -q 'could not append' "$tmp/stderr" && pass=$((pass + 1)) || bad "a failed append is refused by name: $(cat "$tmp/stderr")"
	grep -q 'charged' "$tmp/stderr" && bad "a failed append must never print charged" || pass=$((pass + 1))
	rm -f "$ledger"
	# the append "succeeds" into the void: the charge must read back
	ln -s /dev/null "$ledger"
	t block 'pnpm env:box'
	grep -q 'did not read back' "$tmp/stderr" && pass=$((pass + 1)) || bad "an append that does not read back is refused: $(cat "$tmp/stderr")"
	rm -f "$ledger"
	# the directory cannot be created
	mv "$home/.alethia" "$home/.alethia.bak"
	: >"$home/.alethia"
	t block 'pnpm env:box'
	grep -q 'directory' "$tmp/stderr" && pass=$((pass + 1)) || bad "an unwritable ledger directory is refused: $(cat "$tmp/stderr")"
	rm -f "$home/.alethia"
	mv "$home/.alethia.bak" "$home/.alethia"

	# ── no jq: a priced command is refused, an ordinary one allowed ──
	mkdir -p "$tmp/nojq"
	ln -sf "$(command -v cat)" "$tmp/nojq/cat"
	nojq() { # <block|allow> <command>
		local payload rc got
		payload="$(jq -n --arg c "$2" '{tool_name:"Bash",cwd:"/tmp",tool_input:{command:$c}}')"
		printf '%s' "$payload" | env PATH="$tmp/nojq" HOME="$home" "$BASH" "$self" >/dev/null 2>"$tmp/stderr"
		rc=$?
		case "$rc" in 0) got=allow ;; 2) got=block ;; *) got="crash($rc)" ;; esac
		[ "$got" = "$1" ] && pass=$((pass + 1)) || bad "no jq: want=$1 got=$got : $2"
	}
	nojq block 'pnpm env:box'
	nojq block 'gh workflow run e2e-nightly.yml -f full_bar=true'
	nojq block 'gh run rerun 104'
	nojq block 'aws ec2 run-instances --image-id a'
	nojq allow 'vercel deploy --prod'
	nojq allow 'git status --short'
	nojq allow 'pnpm -F console test'

	# ── the ledger line is well-formed JSON ──
	: >"$ledger"
	run 'pnpm env:box'
	jq -e '.cents == 100 and .rule == "C-BOX" and .provider == "hetzner" and (.ts | type) == "number" and (.utc | test("Z$"))' "$ledger" >/dev/null 2>&1 &&
		pass=$((pass + 1)) || bad "the ledger line is JSON with ts/utc/cents/rule: $(cat "$ledger")"

	# ── one charge per tool call, whether one or both registered copies run ──
	# tu <tool_use_id> <command> — one copy of the hook, with the id in the payload ("" = none)
	tu() {
		local payload
		payload="$(jq -n --arg c "$2" --arg d "$tmp" --arg id "$1" \
			'{tool_name:"Bash",cwd:$d,tool_input:{command:$c}} + (if $id == "" then {} else {tool_use_id:$id} end)')"
		printf '%s' "$payload" | env PATH="$tmp/stub:$PATH" HOME="$home" HCLOUD_CONTEXT= HCLOUD_TOKEN= CLAUDE_PROJECT_DIR="$HOOK_ROOT" ALETHIA_APP_DIR= \
			bash "$self" >/dev/null 2>>"$tmp/stderr"
	}
	# both <tool_use_id> <command> — BOTH registered copies on one payload, one AFTER the other.
	# Sequential on purpose: these cases test the dedupe, not the lock. Claude Code runs the two
	# copies in parallel and the mkdir lock serialises them on macOS, but that lock was measured NOT
	# to be exclusive on the CI runner (2026-12-03), and a probe for it is itself a race — so a
	# parallel run here would test the host, not this file. Where the lock does not hold, two
	# parallel copies both append and both fail the read-back: refused, never under-charged.
	both() {
		local r1 r2
		: >"$tmp/stderr"
		tu "$1" "$2"
		r1=$?
		tu "$1" "$2"
		r2=$?
		RC="$r1$r2"
	}
	lines_in_ledger() { [ -f "$ledger" ] && grep -c . "$ledger" || echo 0; }
	: >"$ledger"
	: >"$tmp/stderr"
	tu toolu_one 'pnpm env:box'
	[ "$(lines_in_ledger)" = 1 ] && [ "$(cents_in_ledger)" = 100 ] && pass=$((pass + 1)) ||
		bad "one copy: one ledger line of EUR 1 (lines=$(lines_in_ledger) cents=$(cents_in_ledger))"
	jq -e '.tool_use == "toolu_one" and .cents == 100' "$ledger" >/dev/null 2>&1 && pass=$((pass + 1)) ||
		bad "the ledger line records the tool_use id as JSON: $(cat "$ledger")"
	: >"$ledger"
	both toolu_both 'pnpm env:box'
	[ "$RC" = 00 ] && [ "$(lines_in_ledger)" = 1 ] && [ "$(cents_in_ledger)" = 100 ] && pass=$((pass + 1)) ||
		bad "both copies, one tool call: both allow and ONE line is written (rc=$RC lines=$(lines_in_ledger)): $(cat "$tmp/stderr")"
	grep -q 'already charged' "$tmp/stderr" && pass=$((pass + 1)) || bad "the second copy says the call is already charged: $(cat "$tmp/stderr")"
	# a command with several charges: the second copy adds none of them
	: >"$ledger"
	both toolu_multi 'pnpm env:box && gcloud compute instances create vm-1'
	[ "$RC" = 00 ] && [ "$(lines_in_ledger)" = 2 ] && [ "$(cents_in_ledger)" = 600 ] && pass=$((pass + 1)) ||
		bad "both copies, a two-charge command: two lines, EUR 6 (rc=$RC lines=$(lines_in_ledger) cents=$(cents_in_ledger))"
	# two GENUINE calls of the same command have different ids: each is charged
	: >"$ledger"
	both toolu_a 'pnpm env:box'
	both toolu_b 'pnpm env:box'
	[ "$(lines_in_ledger)" = 2 ] && [ "$(cents_in_ledger)" = 200 ] && pass=$((pass + 1)) ||
		bad "two tool calls of one command are two charges (lines=$(lines_in_ledger))"
	# no id, or an id that is not a plain token: never deduplicated — the failure is a double charge
	: >"$ledger"
	both '' 'pnpm env:box'
	[ "$RC" = 00 ] && [ "$(lines_in_ledger)" = 2 ] && pass=$((pass + 1)) ||
		bad "no tool_use_id: each copy charges (double, never zero) (rc=$RC lines=$(lines_in_ledger))"
	: >"$ledger"
	tu 'x"}' 'pnpm env:box'
	tu 'x"}' 'pnpm env:box'
	[ "$(lines_in_ledger)" = 2 ] && pass=$((pass + 1)) || bad "an unusable tool_use_id is treated as absent (lines=$(lines_in_ledger))"
	# the second copy must not refuse a call the first admitted at exactly the budget
	now="$(date +%s)"
	printf '{"ts":%s,"cents":7900}\n' "$now" >"$ledger"
	both toolu_edge 'pnpm env:box'
	[ "$RC" = 00 ] && [ "$(cents_in_ledger)" = 8000 ] && pass=$((pass + 1)) ||
		bad "at the budget edge both copies allow one charge (rc=$RC cents=$(cents_in_ledger)): $(cat "$tmp/stderr")"
	# …and over the budget both still refuse, charging nothing
	printf '{"ts":%s,"cents":7950}\n' "$now" >"$ledger"
	both toolu_over 'pnpm env:box'
	[ "$RC" = 22 ] && [ "$(cents_in_ledger)" = 7950 ] && pass=$((pass + 1)) ||
		bad "over the budget both copies refuse and charge nothing (rc=$RC cents=$(cents_in_ledger))"
	# a copy that dedupes still enforces the Hetzner cap: the other copy (the app's older in-tree guard)
	# may have appended a legacy line with no cap check
	printf '{"ts":%s,"cents":2050,"rule":"C-NIGHTLY","provider":"hetzner"}\n{"ts":%s,"cents":2050,"rule":"C-NIGHTLY","action":"x","tool_use":"toolu_legacy"}\n' "$now" "$now" >"$ledger"
	: >"$tmp/stderr"
	tu toolu_legacy 'gh workflow run e2e-nightly.yml -f provider=hetzner -f full_bar=true'
	[ $? = 2 ] && grep -q 'R-HETZNER' "$tmp/stderr" && pass=$((pass + 1)) ||
		bad "a deduplicated Hetzner charge over the cap is still refused: $(cat "$tmp/stderr")"
	# …and a deduplicated non-Hetzner charge is not
	tu toolu_legacy 'gh workflow run e2e-nightly.yml -f provider=gcp -f full_bar=true'
	[ $? = 0 ] && pass=$((pass + 1)) || bad "a deduplicated gcp charge is not refused by the Hetzner cap"
	# an existing line is never rewritten: dedupe only declines to append
	printf '{"ts":%s,"cents":100,"rule":"C-BOX","tool_use":"toolu_old"}\n' "$now" >"$ledger"
	cp "$ledger" "$tmp/ledger.before"
	tu toolu_old 'pnpm env:box'
	cmp -s "$ledger" "$tmp/ledger.before" && pass=$((pass + 1)) || bad "a deduplicated call leaves the ledger byte-identical"
	: >"$ledger"

	echo "  ${pass} passed, ${fail} failed"
	[ "$fail" -eq 0 ]
}

mutation_test() {
	local self="$1" dir ids id killed=0 survived=0 copy
	dir="$(mktemp -d)"
	trap 'rm -rf "$dir"' EXIT
	mkdir -p "$dir/lib"
	cp "${self%/*}/lib/cmdline.sh" "$dir/lib/"
	ids="$(grep -vE '^[[:space:]]*#' "$self" | grep -oE '(refuse|charge) [RC]-[A-Z0-9]+(-[A-Z0-9]+)*' | awk '{print $2}' | sort -u)"
	for id in $ids; do
		copy="$dir/guard-spend.sh"
		sed -E "s/(refuse|charge) $id( |\$)/true $id\\2/g" "$self" >"$copy"
		if SELFTEST_FAILFAST=1 HOOK_ROOT="$HOOK_ROOT" bash "$copy" --self-test >/dev/null 2>&1; then
			survived=$((survived + 1))
			echo "  ✗ mutant SURVIVED: disabling $id fails no self-test case"
		else
			killed=$((killed + 1))
			echo "  ✓ disabling $id fails the self-test"
		fi
	done
	# Targeted mutants — see guard-destroy.sh's mutation_test for the `# @mut` marker convention.
	local names name lib="${self%/*}/lib/cmdline.sh"
	names="$(cat "$self" "$lib" | grep -oE '# @mut(-sub)? [a-z0-9-]+' | awk '{print $3}' | sort -u)"
	for name in $names; do
		cp "$self" "$dir/guard-spend.sh"
		cp "$lib" "$dir/lib/cmdline.sh"
		perl -i -pe 'BEGIN { $n = shift @ARGV }
			if ($next) { if (defined $sub && length $sub) { eval $sub } else { s/^(\s*)\S+/$1true/ } $next = 0 }
			if (/^\s*# \@mut(-sub)? \Q$n\E(?:\s+(.*))?$/) { $next = 1; $sub = $2 }' "$name" "$dir/guard-spend.sh" "$dir/lib/cmdline.sh"
		if cmp -s "$self" "$dir/guard-spend.sh" && cmp -s "$lib" "$dir/lib/cmdline.sh"; then
			survived=$((survived + 1))
			echo "  ✗ marker $name did not apply"
			continue
		fi
		if SELFTEST_FAILFAST=1 HOOK_ROOT="$HOOK_ROOT" bash "$dir/guard-spend.sh" --self-test >/dev/null 2>&1; then
			survived=$((survived + 1))
			echo "  ✗ mutant SURVIVED: disabling @$name fails no self-test case"
		else
			killed=$((killed + 1))
			echo "  ✓ disabling @$name fails the self-test"
		fi
	done
	echo "  ${killed} mutants killed, ${survived} survived"
	[ "$survived" -eq 0 ] && [ "$killed" -gt 0 ]
}

case "${1:-}" in
--self-test | --mutation-test)
	_s="$_self"
	case "$_s" in /*) ;; *) _s="$PWD/$_s" ;; esac
	# The repo whose workflows the table must cover: the app checkout (app_root, lib/cmdline.sh) —
	# in the private harness this file is no longer inside it (#7975).
	HOOK_ROOT="${HOOK_ROOT:-$(app_root "$_s")}"
	if [ "$1" = --self-test ]; then self_test "$_s"; else mutation_test "$_s"; fi
	exit $?
	;;
--status)
	status
	exit 0
	;;
--reprice)
	reprice "${2:-}"
	exit $?
	;;
esac
main
