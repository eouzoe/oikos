# oikos

A declarative development environment built on NixOS.

The name comes from the Greek οἶκος — *dwelling*, *household*. A well-ordered
home from which all work begins. Companion to
[Apeiron](https://github.com/eouzoe/Apeiron), the deterministic execution
fabric.

## Philosophy

A development environment ought to be:

- **Reproducible.** Given the same inputs, every machine converges to the
  same state. No "works on my machine." No tribal knowledge hidden in shell
  history.
- **Declarative.** The configuration *is* the documentation. If something is
  not in the Nix files, it does not exist.
- **Minimal.** Every installed tool earns its place. Defaults are considered
  carefully; nothing is included merely because it is fashionable.
- **Layered.** System configuration, the agent home, and disposable task
  machines are separate concerns. Each layer can be taken on its own.

## Quick start

```sh
git clone https://github.com/eouzoe/oikos
cd oikos
./bootstrap.sh myhost
```

The script installs Nix if it is missing, writes `hosts/myhost/facts.nix`
with your username, builds that host's home, and activates it. Run it again
and it reuses the host and activates again. Add tools by name to
`agentTools` in the facts file and re-run.

One-time per machine: sign in to your coding agent.

## What you get

| Layer | Provided by | Contents |
|-------|-------------|----------|
| System | `systems.<host>` | NixOS base, hardened host defaults |
| Home | `homes.<host>` | Your agent configuration, activated on any machine |
| Task | `oikos-run-task-<name>` | One disposable microVM per task, on a NixOS host |
| Bundle | `oikos-bundle` | Sealed machine state, restored and verified elsewhere |

## Usage

```sh
nix-build -A systems.agent-001 --no-out-link   # the example NixOS host
nix-build -A vms.agent-001                     # its task machines
./result/bin/run-agent-001-vm                  # boot one (replace the placeholder disk first)
oikos-run-task-example                         # run the example task on a NixOS host
```

To bring up a new machine, scaffold its facts and switch its system by your
preferred means:

```sh
nix-build -A newHost -o result
./result/bin/oikos-new-host agent-002
```

New hosts are described by one facts file each: hostname, username, disk,
SSH public key, cache address, and the tools to install. Everything else is
shared.

## License

MIT
