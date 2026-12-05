# aion's own tools, on kai 0.0.13: the Roc compiler and what a launch runs
# beside kai. `kai run build` builds ./aion.
#
# Testing without Vultr: `kai build ubuntu-image --out-link .aion/ubuntu-image`
# then `kai run vm-start` boot a local Ubuntu VM with SSH on 127.0.0.1:2222,
# which `aion customer machine install <slug> <machine> --to 127.0.0.1:2222`
# installs onto; see tools/vm. aion uses the system's own tailscale.
app [kaifile] {
	pf: platform "https://github.com/thebrandonlucas/kai/releases/download/v0.0.13/6T3kaftw9oSnAgw4KkodsGVhroQvVb2LZnxRZCqsWKek.tar.zst",
	std: "https://github.com/thebrandonlucas/kai/releases/download/v0.0.13/std-H7SpbnSTMkdUqJjSYVqXiKRqQUmefutvMTC81Rv2ZYjo.tar.zst",
}

import std.Std

build = ["roc", "build", "src/aion.roc", "--opt=size", "--output=aion"]

# Builds ./aion and puts it in the operator's Nix profile, on PATH, in
# place of an earlier one. Arguments, such as `--profile <path>`, go to
# `nix profile`.
install = Str.join_with(
	[
		"set -eu",
		Str.join_with(build, " "),
		"rm -rf .aion/package && mkdir -p .aion/package/bin && cp aion .aion/package/bin/aion",
		"package=$(nix store add --name aion .aion/package)",
		"nix profile remove aion \"$@\" 2>/dev/null || true",
		"nix profile add \"$package\" \"$@\"",
	],
	"\n",
)

roc = |tool| ["roc", "tools/${tool}/main.roc", "--"]

# The released aion, pinned by its sha256: `kai shell aion` puts it on
# PATH and `kai run aion -- <args>` runs it, with nothing built here.
release = { system: "x86_64-linux", url: "https://github.com/thebrandonlucas/aion/releases/download/v0.5.0/aion-x86_64-linux", sha256: "f5a82c3e217c6e2c9a1e2c399d10a57bbf06897860663cd195840f54fd540d65" }

# Ubuntu 24.04, the stock image aion creates instances from, for the test VM.
ubuntu = "https://cloud-images.ubuntu.com/noble/20261017/noble-server-cloudimg-amd64.img"

kaifile = Std.kaifile([
	Name("aion"),
	Overlay("roc", "github:roc-lang/roc-overlay/0563d2a0ba55a751449c54058328832309b0f3a1"),
	Fetch("aion", [release]),
	# The release has a binary for x86_64 Linux alone.
	FetchUnavailable("aion", ["aarch64-linux"]),
	FetchAll("ubuntu-noble", { url: ubuntu, sha256: "04e8f2461a16a44e78a370284471f29616cdd9baf1893df25807b71f985b6c94" }),
	Environment(
		"cli",
		[
			Overlays(["roc"]),
			Tools(["rocpkgs.nightly-2026-10-21-5349569", "llvmPackages.bintools", "nix", "openssh", "git"]),
		],
	),
	Environment("vm", [Overlays(["roc"]), Tools(["rocpkgs.nightly-2026-10-21-5349569", "qemu_kvm", "cloud-utils", "coreutils"])]),
	Environment("aion", [Tools(["aion"])]),
	Shell("aion", [Use("aion")]),
	Task("aion", [Use("aion"), Run(["aion"])]),
	Task("build", [Use("cli"), Run(build)]),
	Task("install", [Use("cli"), Run(["sh", "-c", install, "install"])]),
	Task("check", [Use("cli"), Run(["roc", "check", "src/aion.roc"])]),
	# An unoptimized aion, for trying a change: `kai run dev customer list`.
	Task("dev", [Use("cli"), Run(["roc", "src/aion.roc", "--"])]),
	Task(
		"format",
		[
			Use("cli"),
			Run(["roc", "fmt", "src/aion.roc", "src/Ansi.roc", "src/Config.roc", "src/Customer.roc", "src/KaiBox.roc", "src/Launch.roc", "src/Liton.roc", "src/SshKey.roc", "src/TailscaleApi.roc", "src/Vultr.roc", "src/VultrApi.roc", "tools/mock/main.roc", "tools/vm/main.roc"]),
		],
	),
	# The image, copied out of the store so qemu can use it as a backing file.
	Build("ubuntu-image", [Use("vm"), Inputs(["ubuntu-noble"]), Run(["sh", "-c", "cp --no-preserve=mode \"$KAI_INPUTS/ubuntu-noble\" image.img"]), Output("image.img")]),
	Task("vm-start", [Use("vm"), Run(roc("vm").concat(["start", ".aion/ubuntu-image"]))]),
	Task("vm-stop", [Use("vm"), Run(roc("vm").concat(["stop"]))]),
	# Stand-ins for the Vultr and Tailscale APIs on 127.0.0.1:8099; see tools/mock.
	Task("mock", [Use("cli"), Run(roc("mock").concat(["8099"]))]),
])
