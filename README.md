# Aion

A small operator tool for Kai boxes: one NixOS server per customer on Vultr,
defined by a `Kaifile.roc` in the customer's own git repository and reached
only over the customer's own tailnet. aion creates that repository from the
[kai-box](https://github.com/thebrandonlucas/kai-box) skeleton with every
secret set, creates and destroys Vultr instances, has kai install them,
manages their tailnet devices, checks them and restores them from backup.
Changes to a box are kai in its repository: `kai machine switch` and `kai
machine rollback`. See `docs/v0.4.md` and `plan-v3.md`, and `kai-issues/`
for what kai is missing.

## Operator setup

aion runs on your own machine, which is on each customer's tailnet; there
is no aion server. Its settings are in `~/.config/aion/`, so it works from
any directory. See `docs/v0.4.md`.

1. Nix with flakes, kai 0.0.13 (the release aion runs) and aion:

   ```sh
   nix profile add github:thebrandonlucas/kai/9b0174df172041f00acb5d5387c65af96cd9950a
   mkdir -p ~/.local/bin
   curl -fL -o ~/.local/bin/aion https://github.com/thebrandonlucas/aion/releases/download/v0.4.0/aion-x86_64-linux
   chmod +x ~/.local/bin/aion
   ```

   or, in a checkout of this repository, `kai shell aion`, which puts the
   release's pinned binary on PATH, and `kai run aion -- <args>`. If
   `~/.local/bin` is not on PATH, add `export PATH="$HOME/.local/bin:$PATH"`
   to your shell's profile.
2. `aion init`, once. It writes `~/.config/aion/config` and makes a recovery
   key, printing its private key once for paper; every box's secrets are
   encrypted to it as well as to your SSH key (`~/.ssh/id_ed25519.pub`). It
   then lists the credential files it still needs, each `chmod 600`:
   - `vultr.env`: `VULTR_API_KEY=`, a sub-user's key that may only manage
     servers, limited to your IP addresses. Run `aion init` with
     `VULTR_API_KEY` set and it writes this file.
   - `b2.env`: `B2_S3_ENDPOINT=`, `B2_BUCKET=`, `B2_KEY_ID=`, `B2_APP_KEY=`,
     a key for the backups bucket alone.
   - `tailscale-oauth`: `TS_OAUTH_CLIENT_ID=`, `TS_OAUTH_CLIENT_SECRET=`, an
     OAuth client of the tailnet with the `auth_keys` and `devices:core`
     scopes and the tag `tag:kai-box`. A customer with a tailnet of its own
     gets `tailscale-oauth-<slug>` beside it.
   - Optionally `AION_ANTHROPIC_FILE=<path>` in the config, a file holding
     the boxes' Anthropic key; without it `customer new` asks.
   - Optionally `liton`: `LITON_URL=`, `LITON_TOKEN=`, your own Liton, which
     follows each box's Feedback tickets, and a token of an operator there:
     `liton pair` on its machine prints a code, and `liton login <code>`
     keeps the token in `~/.config/liton/tokens`, beside its address.

Every setting can be overridden from the environment, for automation;
`aion` alone lists them.

## A customer

```console
$ aion customer new acme --tailnet tail1234.ts.net
$ aion customer up acme             # bills from here on
$ aion customer check acme
$ cd ~/clients/acme && kai machine switch box     # after changing it
$ kai machine rollback box                        # to undo that
$ aion customer down acme
```

The customer's tailnet must already have the policy ONBOARDING.md's step 1
gives, and your machine must be on it (`tailscale switch`).

- `customer new` copies kai-box's `client/` skeleton at the commit
  `AION_TEMPLATE` names, pins the Kaifile's kai-box input to that commit,
  runs `kai update` and sets every secret the Kaifile declares: a
  single-use, pre-approved auth key tagged `tag:kai-box` from the Tailscale
  API, the console's root password, the restic repository
  `<bucket>/<slug>` and its password, Paseo's password and the Anthropic
  key. It prints the root and restic passwords once, for your password
  manager, and commits.
- `customer up` removes any old device of the box's name from the tailnet,
  sets a fresh auth key, builds the box, creates one instance, has kai
  install it, waits for it on the tailnet, writes its host key into
  `~/.ssh/known_hosts` under `acme-box` and its MagicDNS name, commits,
  hands its Feedback to your Liton as `customer feedback` does, when the
  `liton` file is there, and checks it. `--dry-run` builds and shows the
  plan without creating anything.
- `customer feedback` has your Liton follow the box's Feedback tickets,
  as the host `acme`, unless it does already: the box's
  `kai-box-vendor-token` makes a token of its `vendor` role, which keeps
  it to Feedback, and aion gives it to your Liton (hosts.v1) without
  printing it. Your Liton then shows them on its Customer feedback Board,
  and tells each which of its own tickets tracks it, and how it goes. Run
  it again after the box is rebuilt from scratch.
- `customer check` reports the box's health and problems (`kai-box-status`),
  its last backup, the latest snapshot's age and its last restore test, and
  exits non-zero on any problem.
- `customer down` destroys the instance, removes its tailnet device and
  commits.

`aion customer machine new/install/destroy <slug> <machine>` remain for
other machines: `install --to <host[:port]>` installs on a server aion did
not create, such as one in the customer's own account or the local VM
(`tools/vm`, at `127.0.0.1:2222`).

## A lost box

```console
$ aion customer down acme           # if anything of it is left
$ aion customer restore acme
```

`restore` installs the box as `up` does, with the same host key, so no
secret needs rekeying, then runs `kai-box-restore latest` on it: kai-box's
backup.nix stops the services that keep state, restores the latest snapshot
from the box's own B2 repository with the box's own secrets, rebuilds
databases from their dumps and starts the services again. Then it commits
and checks the box.

## Trying aion without billing

`kai run mock` serves stand-ins for the Vultr and Tailscale APIs on
`127.0.0.1:8099`. With `AION_VULTR_URL` and `AION_TAILSCALE_URL` pointing
there and `AION_CONFIG` at a scratch directory, every command runs up to
the SSH wait of an install.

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
