# Aion

A small operator tool for Kai boxes: one NixOS server per customer on Vultr,
defined by a `Kaifile.roc` in the customer's own git repository and reached
only over the customer's own tailnet. aion creates that repository from the
[kai-box](https://github.com/thebrandonlucas/kai-box) skeleton, creates and
destroys Vultr instances and runs `kai machine install` on them. Everything
else is kai in the customer's repository: `kai secret set`, `kai machine
switch`, `kai machine rollback`. See `plan-v3.md`, and `kai-issues/` for what
kai is missing.

## Operator setup

1. Nix with flakes, and aion and kai on PATH. aion is one static x86_64
   Linux binary from the release; kai is 0.0.13, the release aion runs
   (pinned below by its commit), in your Nix profile:

   ```sh
   mkdir -p ~/.local/bin
   curl -fL -o ~/.local/bin/aion https://github.com/thebrandonlucas/aion/releases/download/v0.3.0/aion-x86_64-linux
   chmod +x ~/.local/bin/aion
   nix profile add github:thebrandonlucas/kai/9b0174df172041f00acb5d5387c65af96cd9950a
   ```

   If `~/.local/bin` is not on PATH, add `export PATH="$HOME/.local/bin:$PATH"`
   to your shell's profile. aion runs kai with `nix run` at that same
   commit (or `AION_KAI`). From a checkout, `heavy kai run build` builds
   `./aion`, `heavy kai run install` puts it in your Nix profile instead,
   and `kai run dev -- <args>` runs it unoptimized. restic and age are on
   the boxes; to use them here, `nix shell nixpkgs#restic nixpkgs#age`.
2. A Vultr API key in `.env` as `VULTR_API_KEY=...`. Use a Vultr sub-user
   that may only manage servers, and restrict its key to your IP addresses.
   aion reads `.env` in the current directory, so run it in this checkout
   or export the variables.
3. A recovery key, made offline with `age-keygen -o recovery.key` and kept on
   paper. Put its public recipient in `.env` as
   `AION_RECOVERY_RECIPIENT=age1...`. Every box's secrets are encrypted to it
   as well as to your SSH key, so they survive losing your laptop.
4. Your SSH key at `~/.ssh/id_ed25519` (or set `AION_OPERATOR_KEY` to the
   public key). Vultr creates each instance with it so nixos-anywhere can log
   in, and it stays root's key on the box.
5. A checkout of kai-box at `../kai-box-template` (or set `AION_TEMPLATE` to
   its `client/` directory).

## A customer

```console
$ aion customer new acme-hvac --tailnet tail1234.ts.net
$ cd ~/clients/acme-hvac                  # work through ONBOARDING.md
$ kai update
$ aion customer machine new acme-hvac box --dry-run   # builds; creates nothing
$ aion customer machine new acme-hvac box             # bills from here on
$ git add -A && git commit -m "Install the box"
$ kai machine switch box                  # after changing the Kaifile
$ aion customer machine destroy acme-hvac box
```

`machine new` builds the machine before anything is billed (kai refuses a
missing secret), checks that this laptop is on the customer's tailnet,
creates a stock Ubuntu instance with your key, waits for SSH and runs `kai
--yes machine install`. Then it waits for the box to join the tailnet as
`root@acme-hvac-box`. If the install fails, `aion customer machine install
acme-hvac box` retries it.

`aion customer machine install <slug> <machine> --to <host[:port]>` installs
on a server aion did not create. That covers moving a box into the customer's
own account, and testing on the local VM (`tools/vm`, at `127.0.0.1:2222`).

## A lost box

```console
$ aion customer machine destroy acme-hvac box   # if Vultr still has it
$ cd ~/clients/acme-hvac
$ printf %s "$AUTH_KEY" | kai secret set box tailscale-authkey   # a new key
$ aion customer restore acme-hvac box --dry-run
$ aion customer restore acme-hvac box
```

Remove the dead `acme-hvac-box` from the customer's tailnet in its admin
console first, or the new box joins as `acme-hvac-box-1`; aion refuses
while it is listed. `restore` refuses while `aion/machines/box.json` names
the old instance, and while the auth key is the one the box was installed
with. Then it creates and installs the box as `machine new` does, with the
same host key, so no secret needs rekeying, and runs `kai-box-restore
latest` on it: kai-box's backup.nix stops the services that keep state,
restores the latest snapshot from the box's own B2 repository with the
box's own secrets, rebuilds databases from their dumps and starts the
services again. Set `AION_PLAN` and `AION_REGION` if the old box had
others than the defaults.

## Cost and secret safety

- Each instance create sends exactly one POST, carrying a unique `aion-op-*`
  tag that aion saves to `aion/machines/<machine>.json` before sending. A 4xx
  is a definite rejection. Any other outcome is uncertain: aion looks up the
  instance by its tag and never repeats the POST.
- aion forgets a machine only after Vultr answers its DELETE with `204`. A
  `404` may mean a key for the wrong account.
- The API key is only ever sent in the `Authorization` header. aion never
  decodes the `default_password` Vultr returns, and keeps secrets out of
  arguments, logs and `aion/` files. Customer secrets live only in the repo's
  `secrets/`, encrypted by kai.
- `aion resources` lists every aion-tagged instance, read-only, so orphans
  can be found.
