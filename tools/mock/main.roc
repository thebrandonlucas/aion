# A local stand-in for the Vultr and Tailscale APIs, for trying aion
# without billing anything. It keeps its instances, SSH keys and tailnet
# devices in memory and prints each request it answers.
#
#   roc tools/mock/main.roc -- 8099
#   AION_VULTR_URL=http://127.0.0.1:8099 AION_TAILSCALE_URL=http://127.0.0.1:8099 aion ...
#
# Instances are active at once at 192.0.2.10 (TEST-NET-1), which nothing
# answers, so an install waits for SSH and gives up. POST /mock/devices
# with a device name adds a device to the tailnet, as a box joining would.
app [main!] {
	pf: platform "https://github.com/roc-lang/basic-cli/releases/download/0.26.0/GddgvsGjiNXrHFW6au5i5dUDbTs8FinQdrgE2Gqmw53t.tar.zst",
}

import pf.Duration
import pf.Stdout
import pf.Tcp

Instance : { id : Str, label : Str, main_ip : Str, plan : Str, region : Str, server_status : Str, status : Str, tags : List(Str) }

SshKey : { id : Str, name : Str, ssh_key : Str }

Device : { id : Str, name : Str }

State : { instances : List(Instance), keys : List(SshKey), devices : List(Device), counter : U64 }

Reply : { status : U16, body : Str }

meta = { links: { next: "" } }

json = |status, value| { status, body: Json.to_str(value) }

missing = { status: 404, body: "{\"error\":\"not found\"}" }

# `query` of `path`'s `?a=b&c=d`.
query = |path, name|
	(path.split_on("?").drop_first(1).first() ?? "").split_on("&").keep_oks(|pair| if (pair.starts_with("${name}=")) Ok(pair.drop_prefix("${name}=")) else Err(NotIt)).first() ?? ""

handle : State, Str, Str, Str, Bool -> (State, Reply)
handle = |state, method, path, body, authorized| {
	route = path.split_on("?").first() ?? path
	next = "${U64.to_str(state.counter + 1)}"
	if !authorized and route != "/api/v2/oauth/token" and !route.starts_with("/mock/") {
		return (state, { status: 401, body: "{\"error\":\"unauthorized\"}" })
	}
	if method == "GET" and route == "/v2/ssh-keys" {
		(state, json(200, { ssh_keys: state.keys, meta }))
	} else if method == "POST" and route == "/v2/ssh-keys" {
		decoded : Try({ name : Str, ssh_key : Str }, _)
		decoded = Json.parse(body)
		match decoded {
			Ok(asked) => {
				key = { id: "key-${next}", name: asked.name, ssh_key: asked.ssh_key }
				({ ..state, keys: state.keys.append(key), counter: state.counter + 1 }, json(201, { ssh_key: key }))
			}
			Err(_) => (state, { status: 400, body: "{}" })
		}
	} else if method == "POST" and route == "/v2/instances" {
		decoded : Try({ label : Str, plan : Str, region : Str, tags : List(Str) }, _)
		decoded = Json.parse(body)
		match decoded {
			Ok(asked) => {
				instance = { id: "instance-${next}", label: asked.label, main_ip: "192.0.2.10", plan: asked.plan, region: asked.region, server_status: "ok", status: "active", tags: asked.tags }
				({ ..state, instances: state.instances.append(instance), counter: state.counter + 1 }, json(202, { instance: instance }))
			}
			Err(_) => (state, { status: 400, body: "{}" })
		}
	} else if method == "GET" and route == "/v2/instances" {
		tag = query(path, "tag")
		(state, json(200, { instances: state.instances.keep_if(|i| tag.is_empty() or i.tags.contains(tag)), meta }))
	} else if route.starts_with("/v2/instances/") {
		id = route.drop_prefix("/v2/instances/")
		match state.instances.keep_if(|i| i.id == id) {
			[instance, ..] if method == "GET" => (state, json(200, { instance: instance }))
			[_, ..] if method == "DELETE" => ({ ..state, instances: state.instances.drop_if(|i| i.id == id) }, { status: 204, body: "" })
			_ => (state, missing)
		}
	} else if method == "POST" and route == "/api/v2/oauth/token" {
		if (body.contains("client_id=") and body.contains("client_secret=")) (state, json(200, { access_token: "mock-access-token" })) else (state, { status: 401, body: "{}" })
	} else if method == "POST" and route == "/api/v2/tailnet/-/keys" {
		if (body.contains("\"preauthorized\":true") and body.contains("\"reusable\":false")) ({ ..state, counter: state.counter + 1 }, json(200, { id: "k${next}", key: "tskey-auth-mock${next}" })) else (state, { status: 400, body: "{}" })
	} else if method == "GET" and route == "/api/v2/tailnet/-/devices" {
		(state, json(200, { devices: state.devices }))
	} else if method == "DELETE" and route.starts_with("/api/v2/device/") {
		id = route.drop_prefix("/api/v2/device/")
		if (state.devices.any(|d| d.id == id)) ({ ..state, devices: state.devices.drop_if(|d| d.id == id) }, { status: 200, body: "" }) else (state, missing)
	} else if method == "POST" and route == "/mock/devices" {
		device = { id: "device-${next}", name: body.trim() }
		({ ..state, devices: state.devices.append(device), counter: state.counter + 1 }, json(200, device))
	} else {
		(state, missing)
	}
}

reason = |status|
	match status {
		200 => "OK"
		201 => "Created"
		202 => "Accepted"
		204 => "No Content"
		400 => "Bad Request"
		401 => "Unauthorized"
		_ => "Not Found"
	}

main! = |args| {
	port = U16.from_str(args.map(|a| a.display()).last() ?? "8099") ?? 8099
	listener = Tcp.listen!("127.0.0.1", port, Duration.seconds(5))?
	Stdout.line!("mock Vultr and Tailscale APIs on http://127.0.0.1:${U16.to_str(port)}")?
	var $state = { instances: [], keys: [], devices: [], counter: 0 }
	while Bool.True {
		connection = listener.accept!({ accept_timeout: NoTimeout, io_timeout: Duration.seconds(10) })?
		request_line = connection.read_line!()?.trim()
		var $length = 0
		var $authorized = Bool.False
		var $reading = Bool.True
		while $reading {
			header = connection.read_line!()?.trim()
			lower = header.to_utf8().map(|b| if (b >= 'A' and b <= 'Z') b + 32 else b)
			lowered = Str.from_utf8_lossy(lower)
			if header.is_empty() {
				$reading = Bool.False
			} else if lowered.starts_with("content-length:") {
				$length = U64.from_str(lowered.drop_prefix("content-length:").trim()) ?? 0
			} else if lowered.starts_with("authorization: bearer ") {
				$authorized = Bool.True
			}
		}
		body = if ($length > 0) Str.from_utf8_lossy(connection.read_exactly!($length)?) else ""
		parts = request_line.split_on(" ")
		method = parts.first() ?? ""
		path = parts.get(1) ?? ""
		(state, reply) = handle($state, method, path, body, $authorized)
		$state = state
		Stdout.line!("${method} ${path} -> ${U16.to_str(reply.status)}")?
		connection.write_bytes!("HTTP/1.1 ${U16.to_str(reply.status)} ${reason(reply.status)}\r\nContent-Type: application/json\r\nContent-Length: ${U64.to_str(reply.body.to_utf8().len())}\r\nConnection: close\r\n\r\n${reply.body}".to_utf8())?
	}
	Ok({})
}
