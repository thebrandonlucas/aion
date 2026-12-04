# The Tailscale API, as an OAuth client of the customer's tailnet with the
# auth_keys and devices:core scopes. `auth` is `{ url, token }` as for
# Vultr: https://api.tailscale.com unless a test points it at a mock, and
# an access token. Errors carry the operation and status only; no key,
# token or body is ever printed.
import pf.Http
import http.Request
import http.Response

TailscaleApi := [].{
	default_url = "https://api.tailscale.com"

	Device : { id : Str, name : Str }

	request = |method, path, auth|
		Request.from_method(method)
			.with_uri("${auth.url}${path}")
			.with_timeout(TimeoutMilliseconds(30000))
			.add_header("Authorization", "Bearer ${auth.token}")
			.add_header("User-Agent", "aion")

	unexpected = |operation, response|
		Err(UnexpectedStatus({ operation: "tailscale ${operation}", status: Response.status(response) }))

	is_unreserved = |byte|
		(byte >= 'a' and byte <= 'z') or (byte >= 'A' and byte <= 'Z') or (byte >= '0' and byte <= '9') or byte == '-' or byte == '_' or byte == '.' or byte == '~'

	hex = |nibble| (if (nibble < 10) '0' + nibble else 'A' + nibble - 10)

	# `value` percent-encoded for a form body.
	form_value : Str -> Str
	form_value = |value|
		Str.from_utf8_lossy(value.to_utf8().join_map(|byte| if (is_unreserved(byte)) [byte] else ['%', hex(byte // 16), hex(byte % 16)]))

	# An access token for the OAuth client, good for an hour.
	token! = |url, client_id, client_secret| {
		body = "grant_type=client_credentials&client_id=${form_value(client_id)}&client_secret=${form_value(client_secret)}"
		response = Http.send!(
			Request.from_method(POST)
				.with_uri("${url}/api/v2/oauth/token")
				.with_timeout(TimeoutMilliseconds(30000))
				.add_header("Content-Type", "application/x-www-form-urlencoded")
				.add_header("User-Agent", "aion")
				.with_body(body.to_utf8()),
			{},
		)?
		if Response.status(response) != 200 {
			return unexpected("oauth token", response)
		}
		decoded : Try({ access_token : Str }, _)
		decoded = Http.decode_json_response(response)
		Ok({ url, token: decoded?.access_token })
	}

	# A new auth key: single-use, pre-approved, joining with `tag`, and
	# expiring after a day if unused.
	create_key! = |tag, description, auth| {
		body : { capabilities : { devices : { create : { reusable : Bool, ephemeral : Bool, preauthorized : Bool, tags : List(Str) } } }, expirySeconds : U64, description : Str }
		body = {
			capabilities: { devices: { create: { reusable: Bool.False, ephemeral: Bool.False, preauthorized: Bool.True, tags: [tag] } } },
			expirySeconds: 86400,
			description,
		}
		response = Http.send_json!(request(POST, "/api/v2/tailnet/-/keys", auth), body, {})?
		if Response.status(response) != 200 {
			return unexpected("create auth key", response)
		}
		decoded : Try({ key : Str }, _)
		decoded = Http.decode_json_response(response)
		Ok(decoded?.key)
	}

	devices! = |auth| {
		response = Http.send!(request(GET, "/api/v2/tailnet/-/devices", auth), {})?
		if Response.status(response) != 200 {
			return unexpected("list devices", response)
		}
		decoded : Try({ devices : List(Device) }, _)
		decoded = Http.decode_json_response(response)
		Ok(decoded?.devices)
	}

	delete_device! = |id, auth| {
		response = Http.send!(request(DELETE, "/api/v2/device/${id}", auth), {})?
		if Response.status(response) == 200 {
			Ok({})
		} else {
			unexpected("delete device ${id}", response)
		}
	}
}
