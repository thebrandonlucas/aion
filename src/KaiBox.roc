# The box profile, kai-box's boxes: what aion knows of a box beyond Vultr,
# kai's install and customer repositories. Its secrets, its Tailscale
# device, its B2 backups, its health and its restore. A second kind of box
# would be a second module like this one.
import pf.Cmd
import pf.OsStr
import pf.Path

import Config
import TailscaleApi

KaiBox := [].{
	# kai-box at the commit whose client/ skeleton `customer new` copies,
	# and whose modules the new Kaifile then pins.
	default_template = "github:thebrandonlucas/kai-box/165da7494f70e088bb61a88a4d37881b35991ca6"

	# The skeleton's one machine, <slug>-box on the customer's tailnet.
	machine = "box"

	# The tag the skeleton's tailnet.nix joins with, which the auth key
	# carries and the tailnet policy grants the operator.
	tag = "tag:kai-box"

	host = |slug| "${slug}-${machine}"

	# The secrets the Kaifile declares, in its order: each uncommented
	# Secret("name", ...).
	declared : Str -> List(Str)
	declared = |kaifile|
		kaifile.split_on("\n").keep_oks(
			|line| {
				trimmed = line.trim()
				if trimmed.starts_with("Secret(\"") {
					Ok(trimmed.drop_prefix("Secret(\"").split_on("\"").first() ?? "")
				} else {
					Err(NotASecret)
				}
			},
		)

	# The customer's own OAuth client, ~/.config/aion/tailscale-oauth-<slug>,
	# if there is one, or else the operator's.
	tailscale! = |slug| {
		own = Path.exists!(Path.join(Config.directory!(), "tailscale-oauth-${slug}"))?
		file_setting = if (own) "AION_TAILSCALE_FILE_${slug}" else "AION_TAILSCALE_FILE"
		default_file = if (own) "tailscale-oauth-${slug}" else "tailscale-oauth"
		id = Config.credential!("TS_OAUTH_CLIENT_ID", file_setting, default_file)?
		secret = Config.credential!("TS_OAUTH_CLIENT_SECRET", file_setting, default_file)?
		TailscaleApi.token!(Config.get!("AION_TAILSCALE_URL", TailscaleApi.default_url), id, secret)
	}

	# The box's devices on the tailnet, by its MagicDNS name.
	devices! = |fqdn, auth| Ok(TailscaleApi.devices!(auth)?.keep_if(|device| device.name == fqdn or device.name == "${fqdn}."))

	# Removes every device of the box's name, which only a box of the same
	# name joined with. Nothing else on the tailnet is touched.
	remove_devices! = |fqdn, auth| {
		found = devices!(fqdn, auth)?
		for device in found {
			TailscaleApi.delete_device!(device.id, auth)?
		}
		Ok(found.len())
	}

	# A random password of letters and digits, from /dev/urandom.
	random! = |bytes| {
		made = Cmd.new(OsStr.from_str("sh"))
			.args(["-c", "head -c ${U64.to_str(bytes)} /dev/urandom | base64 | tr -d '\\n/+='"].map(OsStr.from_str))
			.capture!()?
		if (made.to_utf8().len() >= bytes) Ok(made.trim()) else Err(RandomFailed)
	}

	# A yescrypt hash of `password`, given on standard input.
	hash_password! = |password| {
		input = Bytes(password.to_utf8())
		hashed = match Cmd.new(OsStr.from_str("mkpasswd")).args(["-m", "yescrypt", "-s"].map(OsStr.from_str)).stdin(input).capture!() {
			Ok(found) => found
			Err(_) => Cmd.new(OsStr.from_str("nix")).args(["shell", "nixpkgs#mkpasswd", "-c", "mkpasswd", "-m", "yescrypt", "-s"].map(OsStr.from_str)).stdin(input).capture!()?
		}
		if (hashed.starts_with("$y$")) Ok(hashed.trim()) else Err(HashFailed)
	}

	# The B2 repository for `slug`, with the bucket's key: <bucket>/<slug>,
	# or <bucket>/<AION_B2_PREFIX>/<slug> to keep a rehearsal apart.
	restic_env! = |slug| {
		endpoint = Config.credential!("B2_S3_ENDPOINT", "AION_B2_FILE", "b2.env")?
		bucket = Config.credential!("B2_BUCKET", "AION_B2_FILE", "b2.env")?
		key_id = Config.credential!("B2_KEY_ID", "AION_B2_FILE", "b2.env")?
		key = Config.credential!("B2_APP_KEY", "AION_B2_FILE", "b2.env")?
		prefix = Config.get!("AION_B2_PREFIX", "")
		path = if (prefix.is_empty()) "${bucket}/${slug}" else "${bucket}/${prefix}/${slug}"
		Ok(Str.join_with(["RESTIC_REPOSITORY=s3:https://${endpoint}/${path}", "AWS_ACCESS_KEY_ID=${key_id}", "AWS_SECRET_ACCESS_KEY=${key}", ""], "\n"))
	}

	# The Anthropic key: AION_ANTHROPIC_FILE's, or typed without echo.
	anthropic! = || {
		file = Config.get!("AION_ANTHROPIC_FILE", "")
		if file.is_empty() {
			Config.prompt_hidden!("Anthropic API key for the box's room agents")
		} else {
			Ok(Path.read_utf8!(Path.utf8(Config.expand!(file)))?.trim())
		}
	}

	known = ["tailscale-authkey", "root-password-hash", "restic-env", "restic-password", "anthropic-api-key", "paseo-env"]

	# Makes and sets every secret the Kaifile in `directory` declares,
	# through `set!(name, value)`, and gives back those the operator must
	# keep, to print once. A secret this profile doesn't know is refused.
	make_secrets! = |slug, directory, set!| {
		names = declared(Path.read_utf8!(Path.join(directory, "Kaifile.roc"))?)
		unknown = names.drop_if(|name| known.contains(name))
		if !unknown.is_empty() {
			return Err(UnknownSecrets("the Kaifile declares secrets aion can't make: ${Str.join_with(unknown, ", ")}; set them with `kai secret set ${machine} <name>` and commit"))
		}
		var $kept = []
		for name in names {
			if name == "tailscale-authkey" {
				set!(name, mint_key!(slug)?)?
			} else if name == "root-password-hash" {
				password = random!(18)?
				set!(name, hash_password!(password)?)?
				$kept = $kept.append(("root password, for Vultr's web console", password))
			} else if name == "restic-env" {
				set!(name, restic_env!(slug)?)?
			} else if name == "restic-password" {
				password = random!(32)?
				set!(name, password)?
				$kept = $kept.append(("restic password, without which no backup can be read", password))
			} else if name == "anthropic-api-key" {
				set!(name, anthropic!()?)?
			} else if name == "paseo-env" {
				set!(name, "PASEO_PASSWORD=${random!(32)?}\n")?
			}
		}
		Ok($kept)
	}

	# A new single-use, pre-approved auth key for the box.
	mint_key! = |slug| TailscaleApi.create_key!(tag, "aion ${slug}", tailscale!(slug)?)

	# What is wrong with a box, from kai-box-status's health and problems,
	# the last backup's and restore test's results, and the age in hours of
	# the latest snapshot. A box with no backup yet only says so elsewhere.
	Health : { health : Str, problems : List(Str) }
	Run : { time : Str, result : Str }

	problems : Health, Try(Run, _), Try(Run, _), Try(U64, _) -> List(Str)
	problems = |status, backup, restore_test, snapshot_hours| {
		running = if (status.health == "running") [] else ["the system is ${status.health}"]
		backed_up = match backup {
			Ok(run) if run.result != "success" => ["the last backup, at ${run.time}, ended ${run.result}"]
			_ => []
		}
		tested = match restore_test {
			Ok(run) if run.result != "success" => ["the last restore test, at ${run.time}, ended ${run.result}"]
			_ => []
		}
		fresh = match snapshot_hours {
			Ok(hours) if hours > 48 => ["the latest snapshot is ${U64.to_str(hours)} hours old"]
			_ => []
		}
		running.concat(status.problems).concat(backed_up).concat(tested).concat(fresh)
	}
}
