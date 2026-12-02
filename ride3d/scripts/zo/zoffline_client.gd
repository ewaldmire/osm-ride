extends Node
## Talks to a zoffline server directly - no bridge - so the app works the same on Linux and
## Android. Signs in over HTTPS (by IP, accepting zoffline's self-signed certificate), opens
## the TCP control channel (ride-ons arrive here) and the UDP channel (positions), sends our
## PlayerState and collects everyone else on our course.
##
## Produces the same "packet" dictionaries the Python bridge sent, so main.gd's live mode
## handles both: {"me": name, "riders": [...], "rideons": [...]}.

signal status(text: String)

const PB = preload("res://scripts/zo/pb.gd")
const ZC = preload("res://scripts/zo/zcrypto.gd")
const EPOCH := 1414016075            # zoffline world time = (unix time - EPOCH) * 1000
const WAT_RIDE_ON := 4

var host := ""
var https_port := 443
var tcp_port := 3025
var udp_port := 3024
var username := ""
var password := ""

var connected := false
var player_id := 0
var my_name := ""

var _token := ""
var _key := PackedByteArray()
var _tcp := StreamPeerTCP.new()
var _tcp_buf := PackedByteArray()
var _tcp_sn := 0
var _udp := PacketPeerUDP.new()
var _udp_sn := 0
var _others := {}       # id -> {x, y, z, distance, power, t}
var _names := {}        # id -> "F. Last"
var _name_pending := {}
var _rideons_in: Array = []
var _next_packet_ms := 0
var _want_connected := false   # stay connected: reconnect after drops
var _reconnect_at := -1
var _connecting := false


func _base() -> String:
	return "https://%s:%d" % [host, https_port]


func _http(path: String, headers: Array, method: int, body := PackedByteArray()) -> Array:
	var h := HTTPRequest.new()
	add_child(h)
	h.set_tls_options(TLSOptions.client_unsafe())   # zoffline uses a self-signed certificate
	h.timeout = 15.0
	if h.request_raw(_base() + path, PackedStringArray(headers), method, body) != OK:
		h.queue_free()
		return [false, 0, PackedByteArray()]
	var r: Array = await h.request_completed
	h.queue_free()
	return [r[0] == HTTPRequest.RESULT_SUCCESS, r[1], r[3]]


func _auth() -> Array:
	return ["Authorization: Bearer " + _token]


func connect_server() -> bool:
	disconnect_server()
	_want_connected = true
	_connecting = true
	var ok: bool = await _connect_once()
	_connecting = false
	if not ok and _want_connected:
		_reconnect_at = Time.get_ticks_msec() + 5000
	return ok


func _connect_once() -> bool:
	if host.is_empty() or username.is_empty():
		status.emit("Enter the server address and your login")
		return false
	status.emit("Signing in to %s…" % host)
	var form := "username=%s&password=%s&grant_type=password&client_id=Game_Launcher" % [username.uri_encode(), password.uri_encode()]
	var r: Array = await _http("/auth/realms/zwift/protocol/openid-connect/token",
			["Content-Type: application/x-www-form-urlencoded"], HTTPClient.METHOD_POST, form.to_utf8_buffer())
	if not r[0]:
		status.emit("Can't reach %s:%d" % [host, https_port])
		return false
	if r[1] != 200:
		status.emit("Sign-in failed - check username and password")
		return false
	var j = JSON.parse_string((r[2] as PackedByteArray).get_string_from_utf8())
	_token = str(j.get("access_token", "")) if typeof(j) == TYPE_DICTIONARY else ""
	if _token.is_empty():
		status.emit("Sign-in failed - unexpected reply")
		return false

	# Hand the server our own AES key for the live channels; it replies with our player id.
	_key = Crypto.new().generate_random_bytes(32)
	var lr := PackedByteArray()
	PB.w_bytes(lr, 2, _key)
	r = await _http("/api/users/login", _auth() + ["Content-Type: application/x-protobuf"], HTTPClient.METHOD_POST, lr)
	if not r[0] or r[1] != 200:
		status.emit("Server login failed (%d)" % r[1])
		return false
	player_id = PB.get_int(PB.decode(r[2]), 3)

	r = await _http("/api/profiles/me", _auth() + ["Accept: application/json"], HTTPClient.METHOD_GET)
	my_name = username.split("@")[0]
	if r[0] and r[1] == 200:
		var me = JSON.parse_string((r[2] as PackedByteArray).get_string_from_utf8())
		if typeof(me) == TYPE_DICTIONARY:
			my_name = ("%s %s" % [me.get("firstName", ""), me.get("lastName", "")]).strip_edges()

	status.emit("Connecting to the live server…")
	if _tcp.connect_to_host(host, tcp_port) != OK:
		status.emit("Can't open TCP port %d" % tcp_port)
		return false
	var t0 := Time.get_ticks_msec()
	while Time.get_ticks_msec() - t0 < 8000:
		_tcp.poll()
		if _tcp.get_status() != StreamPeerTCP.STATUS_CONNECTING:
			break
		await get_tree().process_frame
	if _tcp.get_status() != StreamPeerTCP.STATUS_CONNECTED:
		status.emit("Can't reach TCP port %d on %s" % [tcp_port, host])
		return false
	var hello := PackedByteArray()
	PB.w_varint(hello, 1, 0)
	PB.w_varint(hello, 2, player_id)
	PB.w_bytes(hello, 7, PackedByteArray())
	PB.w_varint(hello, 10, 0)
	PB.w_varint(hello, 12, 0)
	var inner := PackedByteArray([1, 0])
	inner.append_array(hello)
	_tcp_frame(ZC.encode_packet(inner, _key, ZC.nonce(ZC.RELAY, ZC.TCP_CLIENT, 0, 0), player_id))
	_tcp_sn = 0
	_tcp_buf.clear()

	_udp.close()
	_udp.bind(0)
	_udp.set_dest_address(host, udp_port)
	_udp_sn = 0
	connected = true
	status.emit("Connected as %s" % my_name)
	return true


func disconnect_server() -> void:
	_want_connected = false
	_reconnect_at = -1
	_drop()


func _drop() -> void:
	connected = false
	_tcp.disconnect_from_host()
	_udp.close()
	_others.clear()


func _tcp_frame(pkt: PackedByteArray) -> void:
	var f := PackedByteArray([(pkt.size() >> 8) & 0xFF, pkt.size() & 0xFF])
	f.append_array(pkt)
	_tcp.put_data(f)


static func world_time_ms() -> int:
	return int((Time.get_unix_time_from_system() - EPOCH) * 1000.0)


## s: distance (m ridden), x/y/z (zoffline cm), roadTime, roadPosition, heading, f19, aux3,
## speed_mps, power, cadence_rpm, world, route
func send_state(s: Dictionary) -> void:
	if not connected:
		return
	var wt := world_time_ms()
	var st := PackedByteArray()
	PB.w_varint(st, 1, player_id)
	PB.w_varint(st, 2, wt)
	PB.w_varint(st, 3, int(s["distance"]))
	PB.w_varint(st, 4, int(s["roadTime"]))
	PB.w_varint(st, 6, int(float(s["speed_mps"]) * 3600000.0))   # mm per hour
	PB.w_varint(st, 8, int(s["roadPosition"]))
	PB.w_varint(st, 9, int(float(s["cadence_rpm"]) / 60.0 * 1000000.0))
	PB.w_varint(st, 12, int(s["power"]))
	PB.w_varint(st, 13, int(s["heading"]))
	PB.w_varint(st, 19, int(s["f19"]))
	PB.w_varint(st, 20, int(s["aux3"]))
	PB.w_float(st, 25, float(s["x"]))
	PB.w_float(st, 26, float(s["y"]))
	PB.w_float(st, 27, float(s["z"]))
	PB.w_varint(st, 28, player_id)              # "watching myself" = normal riding
	PB.w_varint(st, 35, int(s["world"]))
	PB.w_varint(st, 39, int(s["route"]))
	var msg := PackedByteArray()
	PB.w_varint(msg, 1, 1)
	PB.w_varint(msg, 2, player_id)
	PB.w_varint(msg, 3, wt)
	PB.w_varint(msg, 4, _udp_sn)
	PB.w_bytes(msg, 7, st)
	PB.w_varint(msg, 10, wt)
	PB.w_varint(msg, 12, wt)
	var inner := PackedByteArray([0])
	inner.append_array(msg)
	_udp.put_packet(ZC.encode_packet(inner, _key, ZC.nonce(ZC.RELAY, ZC.UDP_CLIENT, 0, _udp_sn), player_id, -1, _udp_sn))
	_udp_sn += 1


func _process(_dt: float) -> void:
	if not connected:
		# zoffline cleans up a dead session lazily (on its next keepalive), which can take a
		# just-reconnected session down with it - so keep retrying while we want to be on.
		if _want_connected and not _connecting and _reconnect_at >= 0 and Time.get_ticks_msec() >= _reconnect_at:
			_reconnect_at = -1
			_connecting = true
			status.emit("Reconnecting…")
			var ok: bool = await _connect_once()
			_connecting = false
			if not ok and _want_connected:
				_reconnect_at = Time.get_ticks_msec() + 5000
		return
	var now := Time.get_ticks_msec()
	while _udp.get_available_packet_count() > 0:
		var p := _udp.get_packet()
		if p.size() < 6:
			continue
		var stc := PB.decode(ZC.decode_packet(p, _key, ZC.RELAY, ZC.UDP_SERVER, 0, 0))
		for sb in PB.get_all(stc, 8):
			var s := PB.decode(sb)
			var id := PB.get_int(s, 1)
			if id == 0 or id == player_id:
				continue
			_others[id] = {"x": PB.get_float(s, 25), "y": PB.get_float(s, 26), "z": PB.get_float(s, 27),
				"distance": PB.get_int(s, 3), "power": PB.get_int(s, 12), "t": now,
				"wt": PB.get_int(s, 2), "speed": PB.get_int(s, 6) / 3600000.0}   # sender's time; mm/h -> m/s
			if not _names.has(id):
				_fetch_name(id)
	_tcp.poll()
	if _tcp.get_status() != StreamPeerTCP.STATUS_CONNECTED:
		_drop()
		status.emit("Connection lost - reconnecting in 3 s")
		_reconnect_at = Time.get_ticks_msec() + 3000
		return
	var n := _tcp.get_available_bytes()
	if n > 0:
		var r := _tcp.get_data(n)
		if r[0] == OK:
			_tcp_buf.append_array(r[1])
	while _tcp_buf.size() >= 2:
		var size := (_tcp_buf[0] << 8) | _tcp_buf[1]
		if _tcp_buf.size() < 2 + size:
			break
		var frame := _tcp_buf.slice(2, 2 + size)
		_tcp_buf = _tcp_buf.slice(2 + size)
		# server frames carry no sequence number - count them (the hello ack is 0)
		var stc := PB.decode(ZC.decode_packet(frame, _key, ZC.RELAY, ZC.TCP_SERVER, 0, _tcp_sn))
		_tcp_sn += 1
		for ub in PB.get_all(stc, 9):
			var u := PB.decode(ub)
			if PB.get_int(u, 3) == WAT_RIDE_ON:
				var ro := PB.decode(PB.get_bytes(u, 4))
				_rideons_in.append({"from_id": PB.get_int(ro, 1),
					"from": ("%s %s" % [PB.get_string(ro, 3), PB.get_string(ro, 4)]).strip_edges()})
	for id in _others.keys():
		if now - int(_others[id]["t"]) > 6000:
			_others.erase(id)


## Same shape as the bridge's packets; one every 250 ms (or null).
func take_packet():
	if not connected or Time.get_ticks_msec() < _next_packet_ms:
		return null
	_next_packet_ms = Time.get_ticks_msec() + 250
	var riders := []
	for id in _others:
		var o: Dictionary = _others[id]
		riders.append({"id": id, "name": _names.get(id, "Rider %d" % id), "x": o["x"], "y": o["y"], "z": o["z"],
			"distance": o["distance"], "power": o["power"], "wt": o["wt"], "speed": o["speed"]})
	var got := _rideons_in
	_rideons_in = []
	return {"me": my_name, "riders": riders, "rideons": got}


func _fetch_name(id: int) -> void:
	if _name_pending.has(id):
		return
	_name_pending[id] = true
	# /api/profiles?id= is what the real client uses to label riders
	var r: Array = await _http("/api/profiles?id=%d" % id, [], HTTPClient.METHOD_GET)
	if r[0] and r[1] == 200:
		for pb in PB.get_all(PB.decode(r[2]), 1):
			var p := PB.decode(pb)
			if PB.get_int(p, 1) == id:
				var first := PB.get_string(p, 4)
				var last := PB.get_string(p, 5)
				first = first.strip_edges()
				last = last.strip_edges()
				if not first.is_empty() and not last.is_empty():
					_names[id] = "%s. %s" % [first.left(1), last]
				else:
					_names[id] = first + last   # zoffline's ghosts have only a last name ("2 days ago")
				if _names[id].is_empty():
					_names[id] = "Rider %d" % id
	if not _names.has(id):
		_names[id] = "Rider %d" % id


func give_rideon(to_id: int) -> bool:
	var body := JSON.stringify({"profileId": player_id}).to_utf8_buffer()
	var r: Array = await _http("/api/profiles/%d/activities/0/rideon" % to_id,
			_auth() + ["Content-Type: application/json"], HTTPClient.METHOD_POST, body)
	return r[0] and r[1] == 200


## Post a lap like the real client does, so it lands on the same leaderboard.
func post_lap(segment_id: int, elapsed_ms: int, avg_power: int, weight_kg := 75.0) -> bool:
	var parts := my_name.split(" ", false)
	var res := PackedByteArray()
	PB.w_varint(res, 2, player_id)
	PB.w_varint(res, 3, 1)
	PB.w_varint(res, 4, 1)
	PB.w_varint(res, 5, segment_id)
	PB.w_string(res, 7, (parts[0].left(1) if parts.size() > 0 else "?"))
	PB.w_string(res, 8, (parts[parts.size() - 1] if parts.size() > 1 else my_name))
	PB.w_varint(res, 11, elapsed_ms)
	PB.w_varint(res, 12, 1)
	PB.w_varint(res, 13, int(weight_kg * 1000))
	PB.w_varint(res, 15, avg_power)
	PB.w_varint(res, 16, 1)
	PB.w_string(res, 17, "1970-01-13T14:15:16Z")
	PB.w_varint(res, 21, -1)
	var r: Array = await _http("/api/segment-results", _auth() + ["Content-Type: application/x-protobuf-lite"],
			HTTPClient.METHOD_POST, res)
	return r[0] and r[1] == 200


## Save a finished ride like the real client: create the activity, then finish it with the
## stats and FIT file. Finishing (PUT ?upload-to-strava=true) is what makes zoffline keep the
## FIT, update power curves, save the ride as a ghost and pass it on to Strava etc. if set up.
## Returns the new activity id, or 0 on failure.
func save_activity(name: String, course_id: int, summary: Dictionary, fit: PackedByteArray) -> int:
	var start_s := Time.get_datetime_string_from_unix_time(int(summary["start"])) + "Z"
	var end_s := Time.get_datetime_string_from_unix_time(int(summary["end"])) + "Z"
	var head := PackedByteArray()
	PB.w_varint(head, 2, player_id)
	PB.w_varint(head, 3, course_id)
	PB.w_string(head, 4, name)
	PB.w_string(head, 7, start_s)
	var hdrs := _auth() + ["Content-Type: application/x-protobuf-lite", "Source: open-ride"]
	var r: Array = await _http("/api/profiles/%d/activities" % player_id, hdrs, HTTPClient.METHOD_POST, head)
	if not r[0] or r[1] != 200:
		return 0
	var parsed = JSON.parse_string((r[2] as PackedByteArray).get_string_from_utf8())
	if typeof(parsed) != TYPE_DICTIONARY or not parsed.has("id"):
		return 0
	var id := int(parsed["id"])
	var full := PackedByteArray()
	PB.w_varint(full, 1, id)
	full.append_array(head)
	PB.w_string(full, 8, end_s)
	PB.w_float(full, 9, float(summary["dist"]))
	PB.w_float(full, 12, float(summary["avg_power"]))
	PB.w_float(full, 13, float(summary["max_power"]))
	PB.w_float(full, 14, float(summary["avg_cadence"]))
	PB.w_float(full, 16, float(summary["avg_speed"]))
	PB.w_float(full, 17, float(summary["max_speed"]))
	PB.w_float(full, 18, float(summary["avg_power"]) * float(summary["moving_s"]) / 1000.0)   # kJ ~ kcal
	PB.w_float(full, 19, float(summary["ascent"]))
	PB.w_bytes(full, 24, fit)
	PB.w_string(full, 25, "%s.fit" % start_s.replace(":", "-"))
	PB.w_varint(full, 29, 0)   # cycling
	PB.w_string(full, 31, end_s)
	PB.w_varint(full, 40, int(float(summary["moving_s"]) * 1000.0))
	r = await _http("/api/profiles/%d/activities/%d?upload-to-strava=true" % [player_id, id], hdrs,
			HTTPClient.METHOD_PUT, full)
	return id if r[0] and r[1] == 200 else 0
