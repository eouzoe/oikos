# oikos

A reference implementation for fleets of identical machines, built on NixOS
and Firecracker.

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
  a read-only root, no network, and no standing credentials.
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
| Sandbox | `shared/task-guest.nix`, `tasks/<name>.nix` | One ephemeral Firecracker microVM per task, declared at the task |
| Distribution | `scripts/rollout.sh`, `scripts/run-task.sh` | Staged host updates with rollback; task start/stop with a provenance record |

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
scripts/rollout.sh agent-001 root@agent-001.example.com
```

**Run one task:**

```sh
sudo scripts/run-task.sh example
```

## Usage

```sh
nix-shell -A shell          # development shell with npins
npins update                # move the pins
npins verify                # prove the pins still hash correctly
nix-build -A systems.agent-001 --no-out-link   # build a machine
nix-build -A taskRunner --no-out-link          # build the task guest
scripts/rollout.sh <host> <target>             # staged update with rollback
scripts/run-task.sh <task>                     # run one ephemeral microVM
```

`run-task.sh` requires `/dev/kvm` on the host. Records and console logs land
in `/var/lib/oikos/tasks/<task>/` (override with `OIKOS_STATE_DIR`): the
environment digest (guest toplevel drvPath), the SHA-256 of console output,
the exit status, and the start time.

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
│   └── task-guest.nix          the task guest: Firecracker, read-only root, no network
├── tasks/example.nix           a task declaration: vcpu, mem, timeout
├── scripts/
│   ├── rollout.sh              staged machine updates with rollback
│   └── run-task.sh             ephemeral task microVMs with provenance records
├── default.nix                 build entry: systems, vms, taskRunner, taskSystem, shell
└── .github/workflows/ci.yml    the same two builds as local verification
```

## Verification

Recorded 2026-12-21 on the development host:

- `npins verify` — all five pins pass.
- `systems.agent-001` — evaluates, and builds (`nixos-system-agent-001-26.11.3145`).
- `taskRunner` — evaluates, and builds.
- KVM smoke test — Firecracker 1.18 starts the guest; NixOS 26.11 systemd
  reaches its initrd targets (`lockdown=integrity` refusing autofs4 is the
  expected behaviour).
- `bash -n` — both scripts parse.

CI runs the same two builds.

## Trade-offs and roadmap

- **VMM choice.** Firecracker is the current mainline (upstream v1.19.0,
  2026-12-17; nixpkgs 26.11 ships 1.18.0), with its default seccomp filter
  left enabled per the official production host setup. libkrun 2.0.0
  (2026-12-18) just broke API/ABI compatibility as an embeddable library;
  it is watched, not adopted. cloud-hypervisor v55.0 remains the fallback.
- **Attestation is designed, not built.** The direction is eBPF LSM
  observation inside the guest, signing on the host, sequence and heartbeat
  checks failing closed — a private key that never crosses the hypervisor
  boundary. It is referenced here as a design (see Apeiron's threat model),
  not claimed as implemented.
- **The orchestration plane is anticipated, not built.** Multi-machine,
  multi-project operation across networks calls for a WireGuard mesh as
  transport (self-hosted Headscale v0.29.8, or Tailscale v1.106.7) with
  per-machine keys held by sops-nix or sealed to the TPM. The scheduler
  stays a thin layer by design: `run-task.sh` is today's minimal interface,
  and a resident service is introduced only when real demand shapes it.
- **Not yet implemented:** the Attic binary cache, disko first-install
  declarations (the pin is in place), per-task vsock command channels,
  bounded serial output and an overwatcher watchdog (both from the official
  Firecracker production recommendations).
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
| disko | v1.13.0 |
| sops-nix | master @ 031cadb3 |
| Firecracker | nixpkgs 1.18.0 (upstream v1.19.0) |
