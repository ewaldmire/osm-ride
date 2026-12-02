extends SceneTree
## Byte-for-byte check of scripts/zo/pb.gd + zcrypto.gd against reference vectors made by the
## Python client (which is known to work with zoffline). Run headless:
##   godot --headless --path ride3d --script res://tools/test_zo.gd -- <vectors.txt>

const PB = preload("res://scripts/zo/pb.gd")
const ZC = preload("res://scripts/zo/zcrypto.gd")


func _init() -> void:
	var want := {}
	var path: String = OS.get_cmdline_user_args()[0]
	for line in FileAccess.get_file_as_string(path).split("\n"):
		var parts := line.split(" ")
		if parts.size() == 2:
			want[parts[0]] = parts[1]
	var key := PackedByteArray()
	for i in 32:
		key.append(i)
	var st := PackedByteArray()
	PB.w_varint(st, 1, 17)
	PB.w_varint(st, 2, 381975282162)
	PB.w_varint(st, 3, 1234)
	PB.w_varint(st, 4, 560533)
	PB.w_varint(st, 6, 33800000)
	PB.w_varint(st, 8, 9516190)
	PB.w_varint(st, 9, 1450000)
	PB.w_varint(st, 12, 210)
	PB.w_varint(st, 13, 3815765)
	PB.w_varint(st, 19, 393299)
	PB.w_varint(st, 20, 16828703)
	PB.w_float(st, 25, -167707.5)
	PB.w_float(st, 26, 12336.25)
	PB.w_float(st, 27, -417358.0)
	PB.w_varint(st, 28, 17)
	PB.w_varint(st, 35, 6)
	PB.w_varint(st, 39, -249285615)
	var msg := PackedByteArray()
	PB.w_varint(msg, 1, 1)
	PB.w_varint(msg, 2, 17)
	PB.w_varint(msg, 3, 381975282162)
	PB.w_varint(msg, 4, 5)
	PB.w_bytes(msg, 7, st)
	PB.w_varint(msg, 10, 381975282162)
	PB.w_varint(msg, 12, 381975282162)
	var pb_ok: bool = msg.hex_encode() == want["PB"]
	print("protobuf matches: ", pb_ok)
	if not pb_ok:
		print(" got  ", msg.hex_encode(), "\n want ", want["PB"])
	var inner := PackedByteArray([0])
	inner.append_array(msg)
	var pkt := ZC.encode_packet(inner, key, ZC.nonce(ZC.RELAY, ZC.UDP_CLIENT, 0, 5), 17, -1, 5)
	var got := pkt.slice(0, pkt.size() - 4).hex_encode()
	print("packet matches:   ", got == want["PKT"])
	# round trip: decode what we encoded, as the server would
	var back := ZC.decode_packet(pkt, key, ZC.RELAY, ZC.UDP_CLIENT, 0, 0)
	print("round trip ok:    ", back == inner)
	var d := PB.decode(back.slice(1))
	var st2 := PB.decode(PB.get_bytes(d, 7))
	print("decoded route: ", PB.get_int32(st2, 39), "  x: ", PB.get_float(st2, 25), "  distance: ", PB.get_int(st2, 3))
	quit()
