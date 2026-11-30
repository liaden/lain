# Running lain in a Lima VM

On macOS there is no bwrap and no Landlock. The Lima template at `lima/lain.yaml` starts an Ubuntu 26.04
VM where the sandbox works, and `bin/lain-vm` drives it. The VM mounts nothing from your Mac and forwards no
SSH agent. The checkout lives at `~/lain` in the guest, and nvim, the sandbox and lain all run in the guest.

You need [Lima](https://lima-vm.io) 2.0 or newer (`brew install lima`).

## Start the VM

From your lain checkout:

```bash
bin/lain-vm up
```

`up` starts the VM. If `~/lain` is absent in the guest, it clones the project there and pushes your committed
`HEAD` to it, so uncommitted work is not copied; if `~/lain` exists, `up` keeps it. Then it installs the
toolchain, builds lain, and runs `bin/ci/check-vm` in the guest. That check covers tmux, Landlock, AppArmor,
no host mounts or agent, which sockets a confined call can reach, and the network table. Last, `up` checks from
the Mac that no guest port is forwarded to it. The first run takes a few minutes.

`LAIN_VM_NAME=<name>` selects another VM; the default is `lain`.

## Work in the VM

```bash
bin/lain-vm shell
```

`shell` opens a login shell in `~/lain` with the saved provider keys exported. Run lain there.

Save a provider key with `secret`, which needs the VM running. It reads the key at a hidden prompt and writes
it to `~/.config/lain/provider.env` in the guest. Use a key made for this VM:

```bash
bin/lain-vm secret ANTHROPIC_API_KEY
bin/lain-vm secret OLLAMA_API_KEY
```

## Get work out

Commits stay in the guest until you fetch them:

```bash
bin/lain-vm fetch <branch>
```

`fetch` copies the guest branch to `refs/remotes/lain-vm/<branch>` and prints the full diff of sensitive paths
against `origin/main`. Read that diff before you merge the branch.

## Without Lima

Without Lima, native macOS has no sandbox: bash is approved by the ladder, and secret-reading calls
park for the human. Run `bin/lain-vm up` to get the sandbox.

## Check that confinement is on

In a guest shell, which opens in `~/lain`, the fence reports the Landlock ABI it found:

```bash
target/release/lain-fence --status
```

Then start a chat and make its first bash call. The session journal should hold no `CapabilityDegraded`
record. If it does, the guest kernel lacks Landlock or user namespaces.
