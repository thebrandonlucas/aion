# aion's settings, from anywhere: the environment first, for automation,
# then ~/.config/aion/config, then a default. The config and the
# credential files beside it are KEY=value lines. AION_CONFIG names
# another directory, for tests.
import pf.Cmd
import pf.Env
import pf.OsStr
import pf.Path

Config := [].{
	# The KEY=value pairs of `text`, skipping blank lines and # comments.
	parse : Str -> List((Str, Str))
	parse = |text|
		text.split_on("\n").keep_oks(
			|line| {
				trimmed = line.trim()
				parts = trimmed.split_on("=")
				key = (parts.first() ?? "").trim()
				if trimmed.starts_with("#") or parts.len() < 2 or key.is_empty() {
					Err(NotASetting)
				} else {
					Ok((key, Str.join_with(parts.drop_first(1), "=").trim().drop_prefix("\"").drop_suffix("\"")))
				}
			},
		)

	lookup : List((Str, Str)), Str -> Try(Str, [Missing])
	lookup = |pairs, name|
		match pairs.keep_if(|(key, _)| key == name).last() {
			Ok((_, value)) => Ok(value)
			Err(_) => Err(Missing)
		}

	env! = |name| Env.var_str!(OsStr.from_str(name)) ?? ""

	home! = || Env.var_str!(OsStr.from_str("HOME")) ?? "/"

	# `~/x` as a path in the operator's home.
	expand! = |path| if (path.starts_with("~/")) "${home!()}/${path.drop_prefix("~/")}" else path

	directory! = || {
		named = env!("AION_CONFIG")
		Path.utf8(if (named.is_empty()) "${home!()}/.config/aion" else expand!(named))
	}

	file! = || Path.join(directory!(), "config")

	saved! = || parse(Path.read_utf8!(file!()) ?? "")

	# The setting `name`: the environment's, the config's, or `fallback`.
	get! = |name, fallback| {
		from_env = env!(name)
		if (!from_env.is_empty()) {
			return from_env
		}
		lookup(saved!(), name) ?? fallback
	}

	# A credential: `name` from the environment, or else from the KEY=value
	# file the setting `file_setting` names (by default `default_file` in
	# aion's directory). Neither the value nor the file's contents is ever
	# printed.
	credential! = |name, file_setting, default_file| {
		from_env = env!(name)
		if (!from_env.is_empty()) {
			return Ok(from_env)
		}
		path = expand!(get!(file_setting, Path.display(Path.join(directory!(), default_file))))
		match Path.read_utf8!(Path.utf8(path)) {
			Ok(text) =>
				match lookup(parse(text), name) {
					Ok(value) if !value.is_empty() => Ok(value)
					_ => Err(MissingCredential("${path} has no ${name}"))
				}
			Err(_) => Err(MissingCredential("no ${path}; write ${name}=... there (chmod 600), or set ${name}"))
		}
	}

	# Writes the config, one KEY=value line each.
	write! = |pairs| {
		Path.create_all!(directory!())?
		lines = pairs.map(|(key, value)| "${key}=${value}")
		Path.write_utf8!(file!(), Str.join_with(lines, "\n").concat("\n"))
	}

	# Writes `text` to `path` readable by the operator alone, through
	# standard input so it is never an argument.
	write_private! = |path, text| {
		ran = Cmd.new(OsStr.from_str("sh"))
			.args(["-c", "umask 077 && cat > \"$1\" && chmod 600 \"$1\"", "sh", path].map(OsStr.from_str))
			.stdin(Bytes(text.to_utf8()))
			.run!()?
		if (ran.status == Exited(0)) Ok({}) else Err(CannotWrite(path))
	}

	# A line typed on the terminal without echo, such as a key to paste.
	prompt_hidden! = |label| {
		script = "printf '%s: ' \"$1\" >/dev/tty; stty -echo </dev/tty; IFS= read -r v </dev/tty; stty echo </dev/tty; printf '\\n' >/dev/tty; printf %s \"$v\""
		typed = Cmd.new(OsStr.from_str("sh")).args(["-c", script, "sh", label].map(OsStr.from_str)).capture!()?
		if (typed.trim().is_empty()) Err(NothingTyped(label)) else Ok(typed.trim())
	}
}
