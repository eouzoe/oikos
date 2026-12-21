# oikos

A reference implementation for fleets of identical machines, built on NixOS
and microVMs.

The name comes from the Greek οἶκος — *dwelling*, *household*. A well-ordered
home from which all work begins. Companion to
[Apeiron](https://github.com/eouzoe/Apeiron), the deterministic execution
fabric: Apeiron defines how a task is observed and attested; oikos defines
the machines and microVMs it runs on.

This repository is a reference to be copied and adapted, not a product to be
operated. It first demonstrates a working foundation; everything past that
foundation is iterated against real requirements.

## Philosophy

The environment ought to be:

- **Secure first.** Trust boundaries are drawn before features are added.
  Signing keys never enter a guest. A task runs in a disposable microVM with
  a read-only store, no network, and no standing credentials.
- **Reproducible.** Given the same inputs, every machine converges to the
  same state, because "same" is a closure hash that can be checked, not a
  claim. No "works on my machine." No tribal knowledge hidden in shell
  history.
- **Declarative.** The configuration *is* the documentation. If something is
  not in the Nix files, it does not exist.
- **Minimal.** Every installed tool earns its place. Nothing is included
  merely because it is fashionable.
- **Layered.** System, sandbox, and distribution are separate concerns. Each
  layer can be adopted, replaced, or reimplemented without disturbing the
  others.

## Quick start

**Migrate your agent environment to a new machine** (any operating system
with Nix installed; no NixOS, devenv, or microVM required):

```sh
git clone https://github.com/eouzoe/oikos
cd oikos
./bootstrap.sh myhost   # one command, idempotent; hostname optional (defaults to $HOSTNAME)
```

That installs Nix if missing (portable binary on Linux), scaffolds
`hosts/myhost/facts.nix` with your username (agent layer only), builds
`homes.myhost` in a single Nix evaluation (`homeDirectory` defaults to
your `$HOME`), and activates it. Re-running reuses the existing host and
re-activates. Add tools by name to `agentTools` in the host's `facts.nix`
and re-run `./bootstrap.sh` to install them. An AI agent can drive the
whole migration from that single command; no manual steps remain.

**Verify the whole stack** (optional NixOS layer):

```sh
nix-build -A systems.agent-001 --no-out-link
nix-build -A vms.agent-001
./result/bin/run-agent-001-vm
```

The VM uses the placeholder disk device from `facts.nix`; replace it with a
real disk (or boot on a real host) before expecting the VM to boot.

**Bring up a new machine:**

```sh
nix-build -A newHost -o result
./result/bin/oikos-new-host agent-002   # scaffolds hosts/agent-002/facts.nix
```

Then install this configuration on the new machine by your preferred means,
customise the four per-machine facts it generated (disk device, hostname,
cache address, SSH public key), and switch.

**Run one task** (on a machine running this host system):

```sh
oikos-run-task-example
```

## What you get

| Layer | Provided by | Contents |
|---|---|---|
| System | `hosts/<name>/`, `shared/base.nix` | NixOS 26.11 per machine, TPM2, locked kernel modules, firewall, key-only SSH |
| Sandbox | `shared/task-guest.nix`, `tasks/<name>.nix` | One ephemeral microVM per task, declared in the host configuration; workspace and credentials injected per run |
| Distribution | `pkgs/oikos-rollout.nix`, `pkgs/oikos-push-cache.nix` | Staged host updates with rollback; closure pushes to the binary cache |

## Usage

```sh
nix-shell -A shell          # development shell with npins
npins update                # move the pins
npins verify                # prove the pins still hash correctly
nix-build -A homes.agent-001 --no-out-link     # build the agent home (any OS)
nix-build -A systems.agent-001 --no-out-link   # build a NixOS machine (optional)
nix-build -A rollouts.agent-001 -o result      # staged rollout tool (optional)
./result/bin/oikos-rollout --canary 1 root@host-a
OIKOS_ROLLOUT_CONTINUE=1 ./result/bin/oikos-rollout root@host-b
```

The task launcher requires `/dev/kvm` on the host and runs through the
host's `microvm@<task>` service. Records land in
`/var/lib/oikos/tasks/<task>/record.json` with the task name, account, start
time, output hash, and exit status. Each run injects that account's
credential file (`/var/lib/oikos/accounts/<account>.json` on the host, never
committed) and the task workspace into the guest; both vanish with the
workspace directory when the run ends.

Before real deployment, replace the placeholder SSH public keys and disk
device paths, and note the network addresses are documentation ranges.

## Structure

```text
oikos/
├── npins/                      the single input lock
│   ├── sources.json            nixpkgs 26.11, microvm
│   └── default.nix             generated reader for sources.json
├── hosts/agent-001/            per-machine system entry and its differences
│   ├── system.nix              the system.nix entry point (since NixOS 26.05)
│   ├── facts.nix               per-machine facts (generated by oikos-new-host)
│   └── configuration.nix
├── shared/
│   ├── base.nix                machine baseline: hardening, users, services
│   ├── home.nix                the agent home layer (any operating system)
│   ├── sandbox.nix             opt-in declarative microVM layer
│   └── task-guest.nix          the task guest: cloud-hypervisor, shared host store, no network
├── tasks/example.nix           a task declaration: vcpu, mem, timeout, command
├── env/claude/                 environment content carried into every guest
├── pkgs/
│   ├── oikos-new-host.nix      scaffold a new machine's facts
│   ├── oikos-run-task.nix      ephemeral task microVMs with provenance records
│   ├── oikos-rollout.nix       staged machine updates with rollback
│   └── oikos-push-cache.nix    push the system closure to the binary cache
├── lib.nix                     the single assembly point for hosts, tasks, and env files
├── secretspec.toml             cache token declaration (value lives outside the repo)
├── default.nix                 build entry: systems, vms, rollout, newHost, pushCache, shell
└── .github/workflows/ci.yml    CI builds the same closures as local verification
```

## Layered architecture

```text
┌─────────────────────────────────────────────┐
│  Task         (declared in tasks/)          │  ← ephemeral microVM
├─────────────────────────────────────────────┤
│  Sandbox      (shared/task-guest.nix)       │  ← this repository
├─────────────────────────────────────────────┤
│  Machine      (hosts/<name>/, shared/base)  │  ← this repository
├─────────────────────────────────────────────┤
│  NixOS 26.11  (pinned by npins/sources.json)│
└─────────────────────────────────────────────┘
```

Machine partitioning and datacenter concerns are out of scope. The host runs
directly on bare metal; virtualisation exists only at the sandbox layer,
one task at a time.

## Verification

Recorded 2026-12-21 on the development host:

- `npins verify` — all pins pass.
- `systems.agent-001` — evaluates and builds (declarative host mode;
  hypervisor cloud-hypervisor; the guest mounts the host store read-only
  over virtiofs, so no guest image is built).
- An earlier package-mode run proved the guest mechanics end to end: boot,
  virtiofs workspace, environment links into `~/.claude`, per-account
  credential injection, task execution, and a record with matching output
  hash. The declarative mode reuses the same guest module.
- CI rebuilds the host system, its VM, and the rollout tool on its runner.
  The end-to-end task run needs a NixOS host running this system;
  verification order and remaining gaps are recorded in the maintainers'
  design notes.

## Distribution: your cache, your machines

oikos does not ship a cache of its own. You bring yours — a Cachix cache
(or a self-hosted Attic) under your own account — and CI fills it:

1. Create a binary cache at <https://app.cachix.org> (any name; the
   examples below call it `oikos`).
2. Fork or clone this repository, then set two things in the fork's
   settings: the repository secret `CACHIX_AUTH_TOKEN` (below), and
   optionally the repository variable `CACHIX_CACHE` if your cache is
   named differently.
3. Push. CI builds the host system on GitHub's runners and pushes the
   closure to your cache, signed with your cache's key.
4. On each machine, point `binaryCacheUrl` and `binaryCacheKey` in the
   host's `facts.nix` at your cache (`cachix use <name>` prints both).
   Rollout and rebuilds then substitute by content hash: the only paths
   still built locally on a fresh machine are none at all — everything
   except the fixed-output source tarballs themselves arrives ready-made,
   because CI already built and pushed the exact closure your pins
   describe. A fresh machine measures in segments — fetch the closure,
   switch, run the task — not in recompilation.

Push access needs the token; pull access needs only the public signing
key, so the cache content is verifiable on every machine before it is
trusted. Your token never leaves your fork's secrets and your machines;
nothing about this step involves the upstream project.

Machines with no clone can pull straight from the cache: CI publishes the
activation path per host as a rolling release asset. Bootstrap in
zero-clone mode with the pointer URL and your cache coordinates:

```sh
curl -fsSL https://raw.githubusercontent.com/<you>/oikos/master/bootstrap.sh | \
  OIKOS_POINTER_URL=https://github.com/<you>/oikos/releases/download/bundle-latest/activation-agent-001.txt \
  OIKOS_CACHE_URL=https://<cache>.cachix.org \
  OIKOS_CACHE_KEY="<cache>.cachix.org-1:..." \
  bash
```

This substitutes the prebuilt activation closure and activates it without
cloning the repository on the target machine.

## Binary cache token

The cache lives on Cachix (`oikos`). Push access needs one token, declared
in `secretspec.toml` as `CACHIX_AUTH_TOKEN` and resolved at runtime only:

1. Create the token at <https://app.cachix.org/personal-auth-tokens>
   (the form enables the submit button only after both a Description and an
   Expiration are set).
2. Store it locally in `~/.secrets/oikos.env` (mode 600) as
   `CACHIX_AUTH_TOKEN=...`; never commit it or paste it into Nix files.
3. Optionally mirror it into your fork's GitHub repository secret of the
   same name so your CI can push to your cache. The token is optional
   everywhere: without one, pushes are skipped and builds simply
   substitute from public caches. Local pushes through SecretSpec seed
   the cache by hand:

```sh
nix-build -A pushCaches.agent-001 -o result
./result/bin/oikos-push-cache
```

Machines only need the cache's public signing key, declared per host in
`facts.nix` (`binaryCacheUrl`/`binaryCacheKey`); no token ever reaches a
machine.

## Trade-offs and roadmap

- **VMM choice.** cloud-hypervisor via microvm.nix: it is the hypervisor
  the upstream examples and continuous integration use, and the only one
  supporting the virtiofs shares this design needs (Firecracker throws on
  shares and on `credentialFiles`). Firecracker v1.19.0 (2026-12-17)
  remains the fallback; libkrun 2.0.0 (2026-12-18) just broke API/ABI
  compatibility as an embeddable library and is watched, not adopted.
- **No store disk.** The guest shares the host's store read-only (the
  upstream-recommended arrangement), so there is no per-guest image to
  build, size, or drift. The by-label erofs mounting hazard
  (microvm.nix #605) does not arise.
- **No `lockdown=integrity`.** NixOS kernel modules are unsigned, so
  lockdown refuses to load them and the guest never sees its block devices
  (verified locally). Isolation rests on the read-only shared store, no
  network, and ephemerality. Revisit when module signing lands.
- **Attestation is designed, not built.** The direction is eBPF LSM
  observation inside the guest, signing on the host, sequence and heartbeat
  checks failing closed — a private key that never crosses the hypervisor
  boundary. It is referenced here as a design (see Apeiron's threat model),
  not claimed as implemented.
- **The orchestration plane is anticipated, not built.** Multi-machine,
  multi-project operation across networks calls for a WireGuard mesh as
  transport (self-hosted Headscale v0.29.8, or Tailscale v1.106.7) with
  per-machine keys held by sops-nix or sealed to the TPM. The scheduler
  stays a thin layer by design: the packaged `oikos-run-task-*` launcher is
  today's minimal interface, and a resident service is introduced only when
  real demand shapes it.
- **Not yet implemented:** bare-metal first install automation, per-account
  credential generation, bounded serial output and an overwatcher watchdog
  (from the official Firecracker production recommendations).
- **Stability mechanisms:** every input is pinned in `npins/sources.json`;
  machine updates ride NixOS generations with rollback; CI and local
  verification run identical commands.

## Versions

| Component | Version |
|---|---|
| NixOS | 26.11 (channel snapshot 26.11.3145) |
| Nix | 2.36 |
| npins | 0.5.1 |
| microvm.nix | main @ 030f2256 |
| cloud-hypervisor | nixpkgs (upstream v55.0) |
