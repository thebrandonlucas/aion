app [main!] {
	http: "https://github.com/roc-lang/http/releases/download/1.0.0/6ZUwqYhCS8PU9Mo6MF7oV82ET2o7KYb57CLKDq4cq4sS.tar.zst",
	pf: platform "https://github.com/roc-lang/basic-cli/releases/download/0.26.0/GddgvsGjiNXrHFW6au5i5dUDbTs8FinQdrgE2Gqmw53t.tar.zst",
}

import pf.Cmd
import pf.Duration
import pf.Monotonic
import pf.Env
import pf.OsStr
import pf.Path
import pf.Random
import pf.Stdout

import Ansi
import KaiBox
import Config
import Customer
import Launch
import Liton
import SshKey
import Vultr
import VultrApi

usage = Str.join_with(
	[
		"Aion - a customer's Kai box on Vultr, installed by kai",
		"",
		"Usage:",
		"  aion init                                  settings and the recovery key, once",
		"  aion customer new <slug> --tailnet <magicdns-suffix>   the repository, every secret set",
		"  aion customer up <slug> [--dry-run]        install the box (bills from here on)",
		"  aion customer check <slug>                 its health, backups and restore test",
		"  aion customer down <slug>                  destroy it and remove its tailnet device",
		"  aion customer restore <slug> [--dry-run]   a lost box, from its backup",
		"  aion customer feedback <slug>              have your Liton follow its Feedback",
		"  aion customer list",
		"  aion resources                             aion-tagged Vultr instances (read-only)",
		"",
		"  aion customer machine new <slug> <machine> [--dry-run]",
		"  aion customer machine install <slug> <machine> [--to <host[:port]>]",
		"  aion customer machine destroy <slug> <machine>",
		"",
		"Change a box with `kai machine switch box` in its repository, and undo it",
		"with `kai machine rollback box`. `machine install --to` installs on a server",
		"aion did not create, such as one in the customer's own account.",
		"",
		"Settings, from the environment or ~/.config/aion/config (`aion init`):",
		"  AION_CLIENTS             customer repositories (default: ~/clients)",
		"  AION_TEMPLATE            kai-box at a commit, or a local client directory",
		"  AION_PLAN, AION_REGION   Vultr plan and region (default: ${Vultr.default_plan}, ${Vultr.default_region})",
		"  AION_OPERATOR_KEY        the operator's public key (default: ~/.ssh/id_ed25519.pub)",
		"  AION_RECOVERY_RECIPIENT  the offline recovery key's age recipient",
		"  AION_VULTR_FILE          VULTR_API_KEY (default: ~/.config/aion/vultr.env)",
		"  AION_B2_FILE             B2_S3_ENDPOINT, B2_BUCKET, B2_KEY_ID, B2_APP_KEY (b2.env)",
		"  AION_B2_PREFIX           a path between the bucket and the slug, for rehearsals",
		"  AION_TAILSCALE_FILE      TS_OAUTH_CLIENT_ID, TS_OAUTH_CLIENT_SECRET (tailscale-oauth)",
		"  AION_ANTHROPIC_FILE      the boxes' Anthropic key (default: asked for)",
		"  AION_LITON_FILE          LITON_URL, LITON_TOKEN of your Liton, for Feedback (liton)",
		"  AION_KAI                 kai to run (default: the 0.0.13 release, through nix run)",
		"  AION_CONFIG              another settings directory than ~/.config/aion",
		"  AION_VULTR_URL, AION_TAILSCALE_URL   API base URLs, for tools/mock",
	],
	"\n",
)

is_name_byte : U8 -> Bool
is_name_byte = |byte| (byte >= 'a' and byte <= 'z') or (byte >= '0' and byte <= '9')

# A lowercase DNS label, which is also a valid kai machine and host name.
valid_name : Str -> Bool
valid_name = |name| {
	bytes = name.to_utf8()
	length = bytes.len()
	length > 0
		and length <= 63
		and is_name_byte(bytes.get(0) ?? 0)
		and is_name_byte(bytes.get(length - 1) ?? 0)
		and bytes.all(|byte| is_name_byte(byte) or byte == '-')
}

env_or! = |name, fallback| Config.get!(name, fallback)

read_key! = |path| SshKey.canonical(Path.read_utf8!(path)?)

# kai 0.0.13, the release whose platform and machine plugin the skeleton
# names, run from its flake at the release commit.
release_kai = ["run", "github:thebrandonlucas/kai/9b0174df172041f00acb5d5387c65af96cd9950a", "--"]

# Runs kai in a customer's repository, showing its output: AION_KAI if set,
# or else the release through nix.
kai_command! = |directory, argv| {
	kai = env_or!("AION_KAI", "")
	command = if (kai.is_empty()) Cmd.new(OsStr.from_str("nix")).args(strs(release_kai.concat(argv))) else Cmd.new(Path.to_os_str(Path.absolute!(Path.utf8(Config.expand!(kai)))?)).args(strs(argv))
	Ok(command.cwd(directory))
}

kai! = |directory, argv|
	match kai_command!(directory, argv)?.inherit_stdio().call!() {
		Ok(_) => Ok({})
		Err(_) => Err(KaiFailed(Str.join_with(argv, " ")))
	}

# Sets the machine's secret `name` to `value`, given on standard input.
set_secret! = |directory, name, value| {
	ran = kai_command!(directory, ["secret", "set", KaiBox.machine, name])?.stdin(Bytes(value.to_utf8())).run!()?
	if ran.status != Exited(0) {
		_ = Stdout.line!(Str.from_utf8_lossy(ran.stderr_bytes)) ?? {}
		return Err(KaiFailed("secret set ${KaiBox.machine} ${name}"))
	}
	Stdout.line!("  set ${name}")
}

git! = |directory, argv|
	match Cmd.new(OsStr.from_str("git")).args(strs(argv)).cwd(directory).inherit_stdio().call!() {
		Ok(_) => Ok({})
		Err(_) => Err(GitFailed(Str.join_with(argv, " ")))
	}

# Commits everything in the customer's repository, if anything changed.
commit! = |directory, message| {
	git!(directory, ["add", "-A"])?
	clean = Cmd.new(OsStr.from_str("git")).args(strs(["diff", "--cached", "--quiet"])).cwd(directory).run!()?.status == Exited(0)
	if (clean) Ok({}) else git!(directory, ["commit", "--quiet", "-m", message])
}

show_argv = |argv| Str.join_with(["kai"].concat(argv), " ")

strs = |values| values.map(OsStr.from_str)

# The API key from the environment, or else from AION_VULTR_FILE. It is
# only ever sent in the Authorization header.
auth! = || {
	token = Config.credential!("VULTR_API_KEY", "AION_VULTR_FILE", "vultr.env")?
	Ok({ url: env_or!("AION_VULTR_URL", VultrApi.default_url), token })
}

# The operator's public key: the one the instance is created with for
# nixos-anywhere, root's on the box, and its first Operator.
operator_key! = || read_key!(Path.utf8(Config.expand!(env_or!("AION_OPERATOR_KEY", "~/.ssh/id_ed25519.pub"))))

# The offline recovery key's age recipient, every box's second Operator, so
# its host key and secrets outlive the loss of the operator's own key.
recovery_recipient! = || {
	recipient = env_or!("AION_RECOVERY_RECIPIENT", "")
	if recipient.starts_with("age1") and !recipient.contains(" ") {
		Ok(recipient)
	} else {
		Err(InvalidRecoveryRecipient("AION_RECOVERY_RECIPIENT must be one age1... recipient; `aion init` makes one"))
	}
}

clients_root! = || Ok(Path.utf8(Config.expand!(env_or!("AION_CLIENTS", "~/clients"))))

# A new offline recovery key: its private key is printed once, to be kept
# on paper and nowhere else, and only its recipient is kept.
new_recovery_key! = || {
	made = Cmd.new(OsStr.from_str("nix")).args(strs(["shell", "nixpkgs#age", "-c", "age-keygen"])).capture!()?
	secret = made.split_on("\n").keep_if(|line| line.starts_with("AGE-SECRET-KEY-"))
	recipient = made.split_on("\n").keep_oks(|line| if (line.starts_with("# public key: ")) Ok(line.drop_prefix("# public key: ").trim()) else Err(NotIt))
	match (secret, recipient) {
		([key], [public]) => {
			Stdout.line!(
				Str.join_with(
					[
						Ansi.yellow("The recovery key, shown once. Write it on paper and keep it offline; aion keeps only its recipient:"),
						"  ${key}",
					],
					"\n",
				),
			)?
			Ok(public)
		}
		_ => Err(RecoveryKeyFailed)
	}
}

credential_files = [
	("AION_VULTR_FILE", "vultr.env", "VULTR_API_KEY=... (a sub-user's key, limited to your IP addresses)"),
	("AION_B2_FILE", "b2.env", "B2_S3_ENDPOINT=, B2_BUCKET=, B2_KEY_ID=, B2_APP_KEY= (a key for the backups bucket alone)"),
	("AION_TAILSCALE_FILE", "tailscale-oauth", "TS_OAUTH_CLIENT_ID=, TS_OAUTH_CLIENT_SECRET= (an OAuth client with auth_keys and devices:core, tag:kai-box)"),
	("AION_LITON_FILE", "liton", "LITON_URL=, LITON_TOKEN= (optional: your Liton, which follows each box's Feedback, and an operator's token there)"),
]

# Writes ~/.config/aion/config with every setting in effect now, from the
# environment, an earlier config or the default, making the recovery key
# if there is none, and says which credential files are missing.
init! = || {
	recipient = match recovery_recipient!() {
		Ok(found) => found
		Err(_) => new_recovery_key!()?
	}
	directory = Path.display(Config.directory!())
	var $file_settings = []
	for (setting, file, _) in credential_files {
		$file_settings = $file_settings.append((setting, env_or!(setting, "${directory}/${file}")))
	}
	file_settings = $file_settings
	Config.write!(
		[
			("AION_CLIENTS", env_or!("AION_CLIENTS", "~/clients")),
			("AION_TEMPLATE", env_or!("AION_TEMPLATE", KaiBox.default_template)),
			("AION_PLAN", env_or!("AION_PLAN", Vultr.default_plan)),
			("AION_REGION", env_or!("AION_REGION", Vultr.default_region)),
			("AION_OPERATOR_KEY", env_or!("AION_OPERATOR_KEY", "~/.ssh/id_ed25519.pub")),
			("AION_RECOVERY_RECIPIENT", recipient),
			("AION_ANTHROPIC_FILE", env_or!("AION_ANTHROPIC_FILE", "")),
		]
			.concat(file_settings),
	)?
	# A Vultr key given in the environment is kept in its file.
	vultr_file = Config.expand!(env_or!("AION_VULTR_FILE", "${directory}/vultr.env"))
	vultr_key = Config.env!("VULTR_API_KEY")
	if !vultr_key.is_empty() and !(Path.exists!(Path.utf8(vultr_file))?) {
		Config.write_private!(vultr_file, "VULTR_API_KEY=${vultr_key}\n")?
	}
	_ = operator_key!()?
	Stdout.line!(Ansi.green("Wrote ${Path.display(Config.file!())}"))?
	for (setting, file, contents) in credential_files {
		path = Config.expand!(env_or!(setting, "${directory}/${file}"))
		line = if (Path.exists!(Path.utf8(path))?) "  ok       ${path}" else Ansi.yellow("  missing  ${path}: ${contents}, chmod 600")
		Stdout.line!(line)?
	}
	anthropic = env_or!("AION_ANTHROPIC_FILE", "")
	Stdout.line!(if (anthropic.is_empty()) "  customer new asks for each customer's Anthropic key (or set AION_ANTHROPIC_FILE)" else "  Anthropic key from ${anthropic}")
}

customer_new! = |slug, tailnet| {
	# The box's host name is <slug>-box, which must stay a DNS label.
	if !valid_name(slug) or slug.to_utf8().len() > 59 {
		return Err(InvalidName("use 1-59 lowercase ASCII letters, digits, or internal '-' characters"))
	}
	operator = operator_key!()?
	recovery = recovery_recipient!()?
	directory = Path.join(clients_root!()?, slug)
	if Path.exists!(directory)? {
		return Err(CustomerExists(Path.display(directory)))
	}
	# Every credential the box's secrets need, before anything is made.
	_ = KaiBox.restic_env!(slug)?
	_ = KaiBox.tailscale!(slug)?
	skeleton = Customer.skeleton!(env_or!("AION_TEMPLATE", KaiBox.default_template), Config.expand!)?
	Customer.create!(skeleton.path, directory, { name: slug, root_keys: [operator], operators: [operator, recovery], tailnet })?
	Customer.pin_template!(directory, skeleton.source, skeleton.rev)?
	git!(directory, ["init", "--quiet"])?
	made = match make_customer_secrets!(slug, directory) {
		Ok(kept) => kept
		Err(error) => {
			_ = Stdout.line!(Ansi.red("Setting the secrets failed; delete ${Path.display(directory)} and run `aion customer new` again.")) ?? {}
			return Err(error)
		}
	}
	commit!(directory, "Create ${slug} from kai-box ${skeleton.rev}")?
	Stdout.line!(
		Str.join_with(
			[Ansi.green("Created customer ${slug} in ${Path.display(directory)}, with every secret set"), Ansi.yellow("Keep these in your password manager; they are shown once:")]
				.concat(made.map(|(label, value)| "  ${label}: ${value}"))
				.concat(["Next: aion customer up ${slug}"]),
			"\n",
		),
	)
}

# Locks the new repository's inputs, which `kai secret set` needs, then
# makes and sets every secret its Kaifile declares.
make_customer_secrets! = |slug, directory| {
	kai!(directory, ["update"])?
	KaiBox.make_secrets!(slug, directory, |name, value| set_secret!(directory, name, value))
}

customer_list! = || {
	root = clients_root!()?
	customers = Customer.names!(root)?
	if customers.is_empty() {
		return Stdout.line!("no customers in ${Path.display(root)}")
	}
	for slug in customers {
		directory = Path.join(root, slug)
		machines = Customer.machine_names!(directory)?
		if machines.is_empty() {
			Stdout.line!("${slug}  (no machines)")?
		}
		for machine in machines {
			line = match Customer.read_machine!(directory, machine) {
				Ok(s) => "${slug}  ${machine}  ${s.status}  ${s.address}  vultr ${s.id}  ${s.region} ${s.plan}"
				Err(_) => "${slug}  ${machine}  (no readable aion/machines/${machine}.json)"
			}
			Stdout.line!(line)?
		}
	}
	Ok({})
}

customer_directory! = |slug| {
	directory = Path.join(clients_root!()?, slug)
	if !Path.exists!(directory)? {
		return Err(UnknownCustomer("no customer ${slug} in ${Path.display(clients_root!()?)}"))
	}
	Ok(directory)
}

# A customer's machine is <slug>-<machine>: its Vultr label and its host
# name, which kai's Host reaches by MagicDNS on the customer's tailnet.
host_name = |slug, machine| "${slug}-${machine}"

check_machine_name = |slug, machine|
	if valid_name(machine) and valid_name(host_name(slug, machine)) {
		Ok({})
	} else {
		Err(InvalidName("${host_name(slug, machine)} must be a DNS label of at most 63 lowercase letters, digits and '-'"))
	}

# Refuses unless this laptop is on the customer's tailnet, whose MagicDNS
# suffix `tailscale status --json` names when it is the current one.
check_tailnet! = |directory| {
	tailnet = Customer.tailnet!(directory)?
	if tailnet.is_empty() {
		return Err(NoTailnet("write the customer's MagicDNS suffix, such as tail1234.ts.net, to aion/tailnet"))
	}
	status = Cmd.new(OsStr.from_str("tailscale")).args(strs(["status", "--json"])).capture!() ?? ""
	if status.contains("\"MagicDNSSuffix\": \"${tailnet}\"") {
		Ok(tailnet)
	} else {
		Err(WrongTailnet("this laptop is not on ${tailnet}; find its account with `tailscale switch --list` and run `tailscale switch <account>`"))
	}
}

# `host[:port]` as ssh's host and port options, so a local VM behind a
# forwarded port can stand in for a server.
ssh_target = |target|
	match target.split_on(":") {
		[host, port] => { host, port_options: ["-p", port] }
		_ => { host: target, port_options: [] }
	}

# A fresh server's host key is unknown, and the install replaces it, so this
# probe trusts whatever answers and records nothing.
wait_for_ssh! = |target, attempt| {
	t = ssh_target(target)
	probe = Cmd.new(OsStr.from_str("ssh"))
		.args(strs(t.port_options.concat(["-o", "BatchMode=yes", "-o", "ConnectTimeout=10", "-o", "StrictHostKeyChecking=no", "-o", "UserKnownHostsFile=/dev/null", "-o", "LogLevel=ERROR", "root@${t.host}", "true"])))
		.run!()
	ready = match probe {
		Ok(ran) => ran.status == Exited(0)
		Err(_) => Bool.False
	}
	if ready {
		Ok({})
	} else if attempt >= 30 {
		Err(SshNotReady(target))
	} else {
		Duration.sleep!(Duration.seconds(10))?
		wait_for_ssh!(target, attempt + 1)
	}
}

# ssh's options for an installed box, trusting only the host key kai
# placed, as kai's own commands do.
box_ssh_options! = |directory, machine| {
	public = Path.read_utf8!(Path.join(directory, "secrets/hosts/${machine}.pub"))?
	known_hosts = Path.join(directory, ".kai/aion-known-hosts")
	Path.write_utf8!(known_hosts, "${machine} ${Str.join_with(public.trim().split_on(" ").take_first(2), " ")}\n")?
	Ok(["-o", "BatchMode=yes", "-o", "ConnectTimeout=10", "-o", "UserKnownHostsFile=${Path.display(known_hosts)}", "-o", "GlobalKnownHostsFile=/dev/null", "-o", "StrictHostKeyChecking=yes", "-o", "HostKeyAlias=${machine}", "-o", "LogLevel=ERROR"])
}

# Waits, up to 5 minutes, for the installed box on the tailnet.
wait_for_tailnet! = |directory, machine, host, attempt| {
	probe = Cmd.new(OsStr.from_str("ssh"))
		.args(strs(box_ssh_options!(directory, machine)?.concat(["root@${host}", "true"])))
		.run!()
	ready = match probe {
		Ok(ran) => ran.status == Exited(0)
		Err(_) => Bool.False
	}
	if ready {
		Ok({})
	} else if attempt >= 30 {
		Err(NotOnTailnet("${host} did not join; log in on Vultr's web console as root (the root-password-hash secret) and read `journalctl -u tailscaled-autoconnect`"))
	} else {
		Duration.sleep!(Duration.seconds(10))?
		wait_for_tailnet!(directory, machine, host, attempt + 1)
	}
}

# The instance's public IPv4 once Vultr has installed and booted it,
# polling every 5 seconds for up to 10 minutes.
wait_ready! = |id, auth, attempt| {
	instance = VultrApi.get_instance!(id, auth)?
	match Vultr.ready_address(instance) {
		Ok(address) => Ok(address)
		Err(NotReady) if attempt >= 120 => Err(InstanceNotReady(id))
		Err(NotReady) => {
			Duration.sleep!(Duration.seconds(5))?
			wait_ready!(id, auth, attempt + 1)
		}
	}
}

# After an uncertain POST, the instance the operation tag names, if any.
reconcile! = |operation_tag, auth|
	match VultrApi.list_instances_by_tag!(operation_tag, auth)? {
		[instance] => Ok(instance.id)
		[] => Err(CreateUncertain("no instance is tagged ${operation_tag}; check `aion resources` and Vultr before retrying"))
		_ => Err(CreateUncertain("several instances are tagged ${operation_tag}; delete the extras in Vultr"))
	}

machine_new! = |slug, machine, dry_run| {
	check_machine_name(slug, machine)?
	directory = customer_directory!(slug)?
	if Path.exists!(Customer.machine_path(directory, machine))? {
		return Err(MachineExists("aion/machines/${machine}.json exists; `aion customer machine destroy ${slug} ${machine}` first"))
	}
	label = host_name(slug, machine)
	region = env_or!("AION_REGION", Vultr.default_region)
	plan = env_or!("AION_PLAN", Vultr.default_plan)
	operator = operator_key!()?
	Stdout.line!(Ansi.heading("Building ${machine} for ${slug} before creating anything"))?
	kai!(directory, ["machine", "build", machine])?
	if dry_run {
		Stdout.line!(Ansi.heading("kai's install plan for root@${Launch.example_address}"))?
		kai!(directory, Launch.dry_install_argv(machine, Launch.example_address))?
		body = Vultr.instance_body(label, region, plan, ["<operator key id>"], ["aion", "aion-${slug}", "aion-op-DRY-RUN"])
		return Stdout.line!(
			Str.join_with(
				[
					Ansi.heading("A real run would then"),
					"1. register the operator key if Vultr lacks it, and POST ${VultrApi.default_url}/v2/instances once:",
					"   ${Str.inspect(body)}",
					"2. poll the instance until it is active, then wait for SSH on its IPv4",
					"3. run, in ${Path.display(directory)}: ${show_argv(Launch.install_argv(machine, "<ipv4>"))}",
					"4. wait for root@${label} on the customer's tailnet",
					"",
					Ansi.dim("Dry run: nothing was sent to Vultr."),
				],
				"\n",
			),
		)
	}
	_ = check_tailnet!(directory)?
	auth = auth!()?
	if VultrApi.list_instances_by_tag!("aion-${slug}", auth)?.any(|instance| instance.label == label) {
		return Err(InstanceExists("an aion instance labelled ${label} exists; see `aion resources`"))
	}
	key = VultrApi.ensure_ssh_key!("aion-operator", operator, auth)?
	operation_tag = "aion-op-${U64.to_str(Random.seed_u64!()?)}"
	pending = { address: "", id: "", machine, operation_tag, plan, region, status: "creating" }
	Customer.save_machine!(directory, pending)?
	Stdout.line!(Ansi.heading("Creating instance ${label} (${plan}, ${region}), tagged ${operation_tag}"))?
	body = Vultr.instance_body(label, region, plan, [key.id], ["aion", "aion-${slug}", operation_tag])
	id = match VultrApi.create_instance_once!(body, auth) {
		PostAccepted(instance) => instance.id
		PostRejected(error) => {
			Customer.forget_machine!(directory, machine) ?? {}
			return Err(error)
		}
		PostUncertain(_) => reconcile!(operation_tag, auth)?
	}
	Customer.save_machine!(directory, { ..pending, id })?
	address = wait_ready!(id, auth, 1)?
	Customer.save_machine!(directory, { ..pending, id, address, status: "created" })?
	Stdout.line!(Ansi.heading("Instance ${id} is active at ${address}; waiting for SSH"))?
	install!(slug, machine, address)
}

# Installs the machine with kai over whatever runs at `target`, erasing it:
# the instance `machine new` created, or with --to another server, such as
# one in the customer's own account. Run again after a failed install.
install! = |slug, machine, target| {
	check_machine_name(slug, machine)?
	directory = customer_directory!(slug)?
	saved = Customer.read_machine!(directory, machine)
	address = if (target.is_empty()) (saved?).address else target
	_ = check_tailnet!(directory)?
	installed = match wait_for_ssh!(address, 1) {
		Ok({}) => kai!(directory, Launch.install_argv(machine, address))
		Err(error) => Err(error)
	}
	match installed {
		Ok({}) => {}
		Err(error) => {
			_ = Stdout.line!(Ansi.red("Install failed; the server is still running. Retry with `aion customer machine install ${slug} ${machine}`.")) ?? {}
			return Err(error)
		}
	}
	match saved {
		Ok(state) => Customer.save_machine!(directory, { ..state, status: "installed" })?
		Err(_) => {}
	}
	host = "${host_name(slug, machine)}.${Customer.tailnet!(directory)?}"
	Stdout.line!(Ansi.heading("Installed; waiting for ${host} on the tailnet"))?
	wait_for_tailnet!(directory, machine, host, 1)?
	Stdout.line!(Ansi.green("${slug}'s ${machine} runs at root@${host}"))
}

# "12m 5s", for an operator timing an install or a restore.
minutes = |duration| {
	seconds = Duration.to_seconds(duration)
	"${U64.to_str(seconds // 60)}m ${U64.to_str(seconds % 60)}s"
}

# A customer's box: its repository and its names on the tailnet.
box_of! = |slug| {
	directory = customer_directory!(slug)?
	host = KaiBox.host(slug)
	Ok({ directory, host, fqdn: "${host}.${Customer.tailnet!(directory)?}" })
}

# Writes the box's host key, kept in its repository, into
# ~/.ssh/known_hosts under both its names, replacing any older entry for
# them, so a new box under an old name needs no `ssh-keygen -R`.
trust_box! = |box| {
	public = Path.read_utf8!(Path.join(box.directory, "secrets/hosts/${KaiBox.machine}.pub"))?
	key = Str.join_with(public.trim().split_on(" ").take_first(2), " ")
	known = Config.expand!("~/.ssh/known_hosts")
	for name in [box.host, box.fqdn] {
		_ = Cmd.new(OsStr.from_str("ssh-keygen")).args(strs(["-R", name, "-f", known])).run!()
	}
	script = "mkdir -p \"$(dirname \"$2\")\" && printf '%s\\n' \"$1\" >> \"$2\""
	_ = Cmd.new(OsStr.from_str("sh")).args(strs(["-c", script, "sh", "${box.host},${box.fqdn} ${key}", known])).run!()?
	Ok({})
}

# Runs `command` on the box as root and gives back what it printed.
on_box! = |box, command|
	Cmd.new(OsStr.from_str("ssh"))
		.args(strs(box_ssh_options!(box.directory, KaiBox.machine)?.concat(["root@${box.fqdn}", command])))
		.capture!()

# Mints a fresh single-use key into the repository and removes any device
# left on the tailnet under the box's name, before a new box joins.
prepare_tailnet! = |slug, box| {
	auth = KaiBox.tailscale!(slug)?
	removed = KaiBox.remove_devices!(box.fqdn, auth)?
	if removed > 0 {
		Stdout.line!("removed ${U64.to_str(removed)} old ${box.host} device(s) from the tailnet")?
	}
	set_secret!(box.directory, "tailscale-authkey", KaiBox.mint_key!(slug)?)
}

refuse_if_running! = |slug, box|
	if Path.exists!(Customer.machine_path(box.directory, KaiBox.machine))? {
		Err(MachineExists("aion/machines/${KaiBox.machine}.json records a running box; `aion customer down ${slug}` first"))
	} else {
		Ok({})
	}

# Installs the customer's box on a new instance: a fresh tailnet key, the
# build, the instance, kai's install and the tailnet join, then the host
# key trusted, a commit and a check.
up! = |slug, dry_run| {
	box = box_of!(slug)?
	refuse_if_running!(slug, box)?
	if dry_run {
		return machine_new!(slug, KaiBox.machine, Bool.True)
	}
	_ = check_tailnet!(box.directory)?
	started = Monotonic.now!()
	prepare_tailnet!(slug, box)?
	machine_new!(slug, KaiBox.machine, Bool.False)?
	trust_box!(box)?
	commit!(box.directory, "Install the box")?
	Stdout.line!(Ansi.green("${slug}'s box is up in ${minutes(Monotonic.elapsed!(started))}"))?
	feedback_after!(slug)?
	check!(slug)
}

# The operator's own Liton, from the `liton` credential file: its address
# and an operator's token there.
liton_auth! = || {
	url = Config.credential!("LITON_URL", "AION_LITON_FILE", "liton")?
	token = Config.credential!("LITON_TOKEN", "AION_LITON_FILE", "liton")?
	Ok({ url: url.drop_suffix("/"), token })
}

# Has the operator's Liton follow the box's Feedback tickets, as the host
# <slug>, unless it does already: a token of the box's `vendor` role,
# which kai-box-vendor-token makes on the box, goes from ssh's output
# straight to it, never printed.
feedback! = |slug| {
	box = box_of!(slug)?
	auth = liton_auth!()?
	target = "https://${box.fqdn}"
	existing = Liton.host!(slug, auth)?
	match existing {
		Ok({ status: Online, target: followed, .. }) if followed == target =>
			return Stdout.line!("${auth.url} follows ${slug}'s Feedback already")
		_ => {}
	}
	made = on_box!(box, "kai-box-vendor-token").map_err(|_| NoVendorToken("kai-box-vendor-token failed on root@${box.fqdn}; a box needs kai-box with it: `kai update kai-box` and `kai machine switch box`"))?
	token = made.trim()
	if token.is_empty() {
		return Err(NoVendorToken("kai-box-vendor-token printed no token on root@${box.fqdn}"))
	}
	Liton.follow!({ name: slug, target, label: slug, password: token }, existing, auth)?
	Stdout.line!(Ansi.green("${auth.url} follows ${slug}'s Feedback, as the host ${slug}"))
}

# After an install or a restore: hands the box's Feedback over when aion
# knows the operator's Liton, and says how otherwise, failing nothing.
feedback_after! = |slug|
	match liton_auth!() {
		Err(_) => Stdout.line!("  no Liton credential file: with LITON_URL and LITON_TOKEN there, `aion customer feedback ${slug}` hands its Feedback to your Liton")
		Ok(_) =>
			match feedback!(slug) {
				Ok(_) => Ok({})
				Err(problem) => Stdout.line!(Ansi.yellow("  ${slug}'s Feedback wasn't handed over (${Str.inspect(problem)}); retry with `aion customer feedback ${slug}`"))
			}
	}

# Destroys the box's instance, removes its device from the tailnet and
# commits.
down! = |slug| {
	box = box_of!(slug)?
	if Path.exists!(Customer.machine_path(box.directory, KaiBox.machine))? {
		destroy_instance!(box.directory, KaiBox.machine)?
	}
	removed = KaiBox.remove_devices!(box.fqdn, KaiBox.tailscale!(slug)?)?
	commit!(box.directory, "Take the box down")?
	Stdout.line!(Ansi.green("${slug}'s box is down; ${U64.to_str(removed)} device(s) removed from the tailnet"))
}

# Rebuilds a lost box: installed as `up` does, with the same host key and
# secrets, then kai-box-restore puts the latest of the box's own backups
# back with the box's own secrets.
restore! = |slug, dry_run| {
	box = box_of!(slug)?
	refuse_if_running!(slug, box)?
	restore_command = "kai-box-restore latest"
	if dry_run {
		machine_new!(slug, KaiBox.machine, Bool.True)?
		return Stdout.line!("After the install, restore would run on root@${box.fqdn}: ${restore_command}")
	}
	_ = check_tailnet!(box.directory)?
	started = Monotonic.now!()
	prepare_tailnet!(slug, box)?
	machine_new!(slug, KaiBox.machine, Bool.False)?
	trust_box!(box)?
	Stdout.line!(Ansi.heading("Restoring the latest backup on ${box.fqdn}"))?
	restored = Cmd.new(OsStr.from_str("ssh")).args(strs(box_ssh_options!(box.directory, KaiBox.machine)?.concat(["root@${box.fqdn}", restore_command]))).inherit_stdio().call!()
	if restored.is_err() {
		_ = Stdout.line!(Ansi.red("The restore failed on the installed box. Retry with `ssh root@${box.fqdn} ${restore_command}`.")) ?? {}
		return Err(RestoreFailed(box.fqdn))
	}
	commit!(box.directory, "Restore the box from its backup")?
	Stdout.line!(Ansi.green("Restored ${slug}'s box in ${minutes(Monotonic.elapsed!(started))}"))?
	feedback_after!(slug)?
	check!(slug)
}

# The box's latest snapshot's age in whole hours, computed on the box.
snapshot_age = "t=$(restic-b2 snapshots --json --latest 1 2>/dev/null | grep -o '\"time\":\"[^\"]*\"' | head -1 | cut -d'\"' -f4); [ -n \"$t\" ] && echo $(( ($(date +%s) - $(date -d \"$t\" +%s)) / 3600 ))"

# Says how the box is and fails if anything is wrong: on the tailnet,
# kai-box-status's health and problems, the last backup and restore test,
# and the latest snapshot's age.
check! = |slug| {
	box = box_of!(slug)?
	if on_box!(box, "true").is_err() {
		return Err(BoxUnreachable("root@${box.fqdn} does not answer over the tailnet; see `tailscale status`"))
	}
	decoded : Try(KaiBox.Health, _)
	decoded = Json.parse(on_box!(box, "kai-box-status")?)
	status = decoded?
	read_run! = |name| {
		run : Try(KaiBox.Run, _)
		run = Json.parse(on_box!(box, "cat /var/lib/kai/status.d/${name}.json 2>/dev/null")?)
		run
	}
	backup = read_run!("backup-b2")
	restore_test = read_run!("restore-test-b2")
	hours = match on_box!(box, snapshot_age) {
		Ok(text) => U64.from_str(text.trim()).map_err(|_| NoSnapshot)
		Err(_) => Err(NoSnapshot)
	}
	snapshot = match hours {
		Ok(h) => "${U64.to_str(h)} hours old"
		Err(_) => "none yet"
	}
	show_run = |run| match run {
		Ok(r) => "${r.result} at ${r.time}"
		Err(_) => "none yet"
	}
	Stdout.line!(
		Str.join_with(
			[
				"${box.host}: ${status.health} on ${box.fqdn}",
				"  last backup:       ${show_run(backup)}",
				"  latest snapshot:   ${snapshot}",
				"  last restore test: ${show_run(restore_test)}",
			],
			"\n",
		),
	)?
	problems = KaiBox.problems(status, backup, restore_test, hours)
	if problems.is_empty() {
		return Stdout.line!(Ansi.green("  no problems"))
	}
	for problem in problems {
		Stdout.line!(Ansi.red("  ${problem}"))?
	}
	Err(BoxUnhealthy(slug))
}

# Deletes the machine's instance and forgets it once Vultr confirms.
destroy_instance! = |directory, machine| {
	state = Customer.read_machine!(directory, machine)?
	if state.id.is_empty() {
		return Err(NoInstanceId("${machine} has no instance id; look for tag ${state.operation_tag} in Vultr"))
	}
	VultrApi.delete_instance!(state.id, auth!()?)?
	Customer.forget_machine!(directory, machine)?
	Stdout.line!("deleted instance ${state.id}")
}

destroy! = |slug, machine| {
	destroy_instance!(customer_directory!(slug)?, machine)?
	Stdout.line!("remove ${host_name(slug, machine)} from the customer's tailnet in its admin console, or use `aion customer down`")
}

# aion-tagged instances as Vultr reports them; reads only.
resources! = || {
	instances = VultrApi.list_instances_by_tag!("aion", auth!()?)?
	if instances.is_empty() {
		return Stdout.line!("no aion instances")
	}
	for i in instances {
		Stdout.line!("${i.label}  instance ${i.id}  ${i.status}/${i.server_status}  ${i.main_ip}  ${i.region} ${i.plan}  ${Str.join_with(i.tags, ",")}")?
	}
	Ok({})
}

main! = |args| {
	arguments = args.map(OsStr.display)
	match arguments {
		["customer", "new", slug] => Err(NoTailnet("name the customer's tailnet: aion customer new ${slug} --tailnet <magicdns-suffix>"))
		["customer", "new", slug, "--tailnet", tailnet] => customer_new!(slug, tailnet)
		["init"] => init!()
		["customer", "list"] => customer_list!()
		["customer", "machine", "new", slug, machine] => machine_new!(slug, machine, Bool.False)
		["customer", "machine", "new", slug, machine, "--dry-run"] => machine_new!(slug, machine, Bool.True)
		["customer", "machine", "install", slug, machine] => install!(slug, machine, "")
		["customer", "machine", "install", slug, machine, "--to", target] => install!(slug, machine, target)
		["customer", "machine", "destroy", slug, machine] => destroy!(slug, machine)
		["customer", "up", slug] => up!(slug, Bool.False)
		["customer", "up", slug, "--dry-run"] => up!(slug, Bool.True)
		["customer", "check", slug] => check!(slug)
		["customer", "feedback", slug] => feedback!(slug)
		["customer", "down", slug] => down!(slug)
		["customer", "restore", slug] => restore!(slug, Bool.False)
		["customer", "restore", slug, "--dry-run"] => restore!(slug, Bool.True)
		["resources"] => resources!()
		_ => Stdout.line!(usage)
	}
}
