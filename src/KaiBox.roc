# The box profile, kai-box's boxes: what aion knows of a kai-box box, beyond Vultr, kai's
# install and customer repositories. Its secrets, its Tailscale device, its
# B2 backups, its health and its restore. A second kind of box would be a
# second module like this one.
KaiBox := [].{
	# kai-box at the commit whose client/ skeleton `customer new` copies,
	# and whose modules the new Kaifile then pins.
	default_template = "github:thebrandonlucas/kai-box/0f088402e8cc6a51025f8f9679307312744bfa58"

	# The skeleton's one machine, <slug>-box on the customer's tailnet.
	machine = "box"

	# The tag the skeleton's tailnet.nix joins with, which the auth key
	# carries and the tailnet policy grants the operator.
	tag = "tag:kai-box"
}
