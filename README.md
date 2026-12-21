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
  a read-only store disk, no network, and no standing credentials.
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

## Architecture

| Layer | Provided by | Contents |
|---|---|---|
| System | `hosts/<name>/`, `shared/base.nix` | NixOS 26.11 per machine, TPM2, locked kernel modules, firewall, key-only SSH |
| Sandbox | `shared/task-guest.nix`, `tasks/<name>.nix` | One ephemeral microVM per task, declared in the host configuration (microvm.nix declarative mode, cloud-hypervisor, host store shared read-only); workspace and credentials injected per run |
| Distribution | `pkgs/oikos-rollout.nix`, `pkgs/oikos-run-task.nix` | Staged host updates with rollback; task start/stop via the host's `microvm@task` service with a provenance record |

```text
┌─────────────────────────────────────────────┐
│  Task         (declared in tasks/)          │  ← ephemeral Firecracker microVM
├─────────────────────────────────────────────┤
│  Sandbox      (shared/task-guest.nix)       │  ← this repository
├─────────────────────────────────────────────┤
│  Machine      (hosts/<name>/, shared/base)  │  ← this repository
├─────────────────────────────────────────────┤
│  NixOS 26.11  (pinned by npins/sources.json)│
└─────────────────────────────────────────────┘
```

Machine partitioning and datacenter concerns are out of scope. The host runs
directly on bare metal; virtualization exists only at the sandbox layer,
one task at a time.

## Quick start

**Verify the whole stack:**

```sh
git clone https://github.com/eouzoe/oikos
cd oikos
nix-build -A systems.agent-001 --no-out-link
nix-build -A taskRunner --no-out-link
nix-build -A vms.agent-001
./result/bin/run-agent-001-vm
```

**Update one machine (canary first):**

```sh
nix-build -A rollout -o result
./result/bin/oikos-rollout root@agent-001.example.com
```

**Run one task** (on a machine running this host system):

```sh
oikos-run-task-example
```

## Usage

```sh
nix-shell -A shell          # development shell with npins
npins update                # move the pins
npins verify                # prove the pins still hash correctly
nix-build -A systems.agent-001 --no-out-link   # build a machine
nix-build -A runTask --no-out-link             # build the task launcher
nix-build -A rollout --no-out-link             # build the rollout tool
```

The task launcher requires `/dev/kvm` on the host. Records and console logs
land in `/var/lib/oikos/tasks/<task>/`: the environment digest (guest
toplevel drvPath), the SHA-256 of the task output, the exit status, and the
start time. Each run injects that account's credential file
(`/var/lib/oikos/accounts/<account>.json` on the host, never committed) and
the task workspace into the guest; both vanish with the workspace directory
when the run ends.

Before real deployment, replace the placeholder SSH public keys and disk
device paths, and note the network addresses are documentation ranges.

## Structure

```text
oikos/
├── npins/                      the single input lock
│   ├── sources.json            nixpkgs 26.11, home-manager, microvm, disko, sops-nix
│   └── default.nix             generated reader for sources.json
├── hosts/agent-001/            per-machine system entry and its one-line differences
│   ├── system.nix              the NixOS 26.05+ system.nix entry point
│   └── configuration.nix
├── shared/
│   ├── base.nix                machine baseline: hardening, users, services
│   └── task-guest.nix          the task guest: cloud-hypervisor, read-only store, no network
├── tasks/example.nix           a task declaration: vcpu, mem, timeout
├── pkgs/
│   ├── oikos-rollout.nix       staged machine updates with rollback
│   └── oikos-run-task.nix      ephemeral task microVMs with provenance records
├── lib.nix                     the single assembly point for hosts, tasks, and env files
├── default.nix                 build entry: systems, vms, runTask, rollout, shell
└── .github/workflows/ci.yml    the same two builds as local verification
```

## Verification

Recorded 2026-12-21 on the development host:

- `npins verify` — all pins pass.
- `systems.agent-001` — evaluates (declarative host mode, ro-store share).
- Earlier package-mode run proved the guest mechanics (boot, virtiofs
  workspace, env links, credential injection, task execution, record);
  the declarative host mode reuses the same guest module.
- `bash -n` — both packaged launchers parse.

CI rebuilds everything on its runner; the end-to-end task run needs a
NixOS host running this system and is covered by the verification order in
the design notes.

## Distribution

CI builds everything once on GitHub's runners and, when the
`CACHIX_AUTH_TOKEN` repository secret is set, pushes the closures to a
Cachix binary cache. Machines never rebuild locally: they substitute by
content hash from the cache (plus cache.nixos.org), so a fresh machine
measures in segments — fetch the closure, boot the guest, run the task —
not in recompilation. Point `binaryCacheUrl` and `binaryCacheKey` in a
host's `facts.nix` at your cache (Cachix, or a self-hosted Attic) and
rollout trusts it declaratively; empty values disable it. Push access
needs the token; pull access needs only the public signing key, so the
cache content is verifiable on every machine before it is trusted.

## Binary cache token

The cache lives on Cachix (`oikos`). Push access needs one token, declared
in `secretspec.toml` as `CACHIX_AUTH_TOKEN` and resolved at runtime only:

1. Create the token at <https://app.cachix.org/personal-auth-tokens>
   (the form enables the submit button only after both a Description and an
   Expiration are set).
2. Store it locally in `~/.secrets/oikos.env` (mode 600) as
   `CACHIX_AUTH_TOKEN=...`; never commit it or paste it into Nix files.
3. Mirror it into the GitHub repository secret of the same name so CI can
   push. Local pushes run through SecretSpec:

```sh
nix-build -A pushCache -o result
./result/bin/oikos-push-cache
```

Machines only need the cache's public signing key, declared per host in
`facts.nix` (`binaryCacheUrl`/`binaryCacheKey`); no token ever reaches a
machine.

## Trade-offs and roadmap

- **VMM choice.** cloud-hypervisor via microvm.nix: it is the hypervisor
  the upstream flake examples and CI use, and the only one supporting the
  virtiofs shares this design needs (Firecracker throws on shares and on
  `credentialFiles`). Firecracker v1.19.0 (2026-12-17) remains the
  fallback; libkrun 2.0.0 (2026-12-18) just broke API/ABI compatibility as
  an embeddable library and is watched, not adopted.
- **Store disk is squashfs, not erofs.** erofs images are mounted by label
  upstream, and a libblkid minix-magic collision can leave the guest
  waiting on a by-label device that never appears (microvm.nix #605).
  squashfs mounts `/dev/vda` directly.
- **No `lockdown=integrity`.** NixOS kernel modules are unsigned, so
  lockdown refuses to load them and the guest never sees its block devices
  (verified locally). Isolation rests on the read-only store disk, no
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
- **Not yet implemented:** the Attic binary cache, disko first-install
  declarations, per-task vsock command channels, bounded serial output and
  an overwatcher watchdog (from the official Firecracker production
  recommendations).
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
