# The builders' Liton, which follows each box's Feedback tickets as a
# host of its own (Liton's docs/protocol.md, Federation and Hosts). `auth`
# is `{ url, token }`: its address and a token of one of its operators.
# Errors carry the operation and status only; no token or body is ever
# printed.
import pf.Http
import http.Request
import http.Response

Liton := [].{
	Status : [Connecting, Online, Offline, Error(Str), Disabled]

	Host : { name : Str, target : Str, status : Status }

	# A hosts.v1 call's answer, as Liton's Protocol.Answer, a Try, gives it,
	# whose JSON this Roc decodes as these tags alone.
	Answer : [Ok([Hosts(List(Host)), Accepted, Rejected(Str)]), Err({ code : Str, message : Str })]

	call! = |operation, request, auth| {
		body = "{\"capability\":\"hosts.v1\",\"request\":${request}}"
		response = Http.send!(
			Request.from_method(POST)
				.with_uri("${auth.url}/liton/v1/call")
				.with_timeout(TimeoutMilliseconds(30000))
				.add_header("Authorization", "Bearer ${auth.token}")
				.add_header("Content-Type", "application/json")
				.add_header("User-Agent", "aion")
				.with_body(body.to_utf8()),
			{},
		)?
		if Response.status(response) != 200 {
			return Err(UnexpectedStatus({ operation: "liton ${operation}", status: Response.status(response) }))
		}
		decoded : Try(Answer, _)
		decoded = Json.parse(Str.from_utf8_lossy(Response.body(response)))
		match decoded {
			Ok(Ok(answered)) => Ok(answered)
			Ok(Err({ code, .. })) => Err(LitonRefused({ operation: "liton ${operation}", code }))
			Err(_) => Err(LitonUnreadable("liton ${operation}"))
		}
	}

	# Whether the builders' Liton follows `host` with a token that works, or
	# hasn't asked it yet, as just after it was added.
	following : Host -> Bool
	following = |host|
		match host.status {
			Online | Connecting => Bool.True
			_ => Bool.False
		}

	# The host called `name`, or `NoHost` if the builders' Liton has none.
	host! = |name, auth|
		match call!("hosts", "\"ListHosts\"", auth)? {
			Hosts(hosts) => Ok(hosts.find_first(|host| host.name == name).map_err(|_| NoHost))
			_ => Err(LitonUnreadable("liton hosts"))
		}

	# Follows the box at `target` as the host `name`, with a vendor token
	# of the box's, `password`: added, or given the new token if it is
	# there already, as after the box was rebuilt.
	follow! = |{ name, target, label, password }, existing, auth| {
		request =
			match existing {
				Ok(_) => "{\"UpdateHost\":${Json.to_str({ name, target, label, password })}}"
				Err(_) => "{\"AddHost\":${Json.to_str({ name, kind: "Liton", target, label, password })}}"
			}
		match call!("follow ${name}", request, auth)? {
			Accepted => Ok({})
			Rejected(why) => Err(LitonRejected(why))
			_ => Err(LitonUnreadable("liton follow ${name}"))
		}
	}
}
