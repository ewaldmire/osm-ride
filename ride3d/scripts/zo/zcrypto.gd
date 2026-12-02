extends RefCounted
## zoffline's packet encryption, built on Godot's AES.
##
## Packets use AES-256-GCM with a 12-byte nonce, but zoffline never verifies the GCM tag
## (its decoder calls decrypt() and drops the last 4 bytes). So only GCM's counter-mode
## part is needed: keystream block i = AES(nonce || BE32(2 + i)). We send 4 zero bytes in
## place of the tag. Packet = [flags][ri?][ci?][sn?][ciphertext][4-byte tag].

const RELAY := 1
const UDP_CLIENT := 1
const UDP_SERVER := 2
const TCP_CLIENT := 3
const TCP_SERVER := 4


static func nonce(dt: int, ct: int, ci: int, sn: int) -> PackedByteArray:
	var b := PackedByteArray([0, 0])
	b.append_array(_be16(dt))
	b.append_array(_be16(ct))
	b.append_array(_be16(ci))
	b.append_array(_be32(sn))
	return b


static func ctr(key: PackedByteArray, n12: PackedByteArray, data: PackedByteArray) -> PackedByteArray:
	var blocks := int(ceil(data.size() / 16.0))
	if blocks == 0:
		return PackedByteArray()
	var counters := PackedByteArray()
	for i in blocks:
		counters.append_array(n12)
		counters.append_array(_be32(2 + i))
	var aes := AESContext.new()
	aes.start(AESContext.MODE_ECB_ENCRYPT, key)
	var ks := aes.update(counters)
	aes.finish()
	var out := data.duplicate()
	for i in out.size():
		out[i] = out[i] ^ ks[i]
	return out


## ri/ci/sn < 0 means "not in the header".
static func encode_packet(payload: PackedByteArray, key: PackedByteArray, n12: PackedByteArray,
		ri := -1, ci := -1, sn := -1) -> PackedByteArray:
	var flags := 0
	var header := PackedByteArray()
	if ri >= 0:
		flags |= 4
		header.append_array(_be32(ri))
	if ci >= 0:
		flags |= 2
		header.append_array(_be16(ci))
	if sn >= 0:
		flags |= 1
		header.append_array(_be32(sn))
	var out := PackedByteArray([flags])
	out.append_array(header)
	out.append_array(ctr(key, n12, payload))
	out.append_array(PackedByteArray([0, 0, 0, 0]))
	return out


## Returns the plaintext with the 4 tag bytes already stripped. The header's ci/sn (when
## present) override the ones passed in, like the reference implementation.
static func decode_packet(data: PackedByteArray, key: PackedByteArray, dt: int, ct: int,
		ci: int, sn: int) -> PackedByteArray:
	var flags := data[0]
	var s := 1
	if flags & 4:
		s += 4
	if flags & 2:
		ci = (data[s] << 8) | data[s + 1]
		s += 2
	if flags & 1:
		sn = (data[s] << 24) | (data[s + 1] << 16) | (data[s + 2] << 8) | data[s + 3]
		s += 4
	var plain := ctr(key, nonce(dt, ct, ci, sn), data.slice(s))
	return plain.slice(0, maxi(0, plain.size() - 4))


static func _be16(v: int) -> PackedByteArray:
	return PackedByteArray([(v >> 8) & 0xFF, v & 0xFF])


static func _be32(v: int) -> PackedByteArray:
	return PackedByteArray([(v >> 24) & 0xFF, (v >> 16) & 0xFF, (v >> 8) & 0xFF, v & 0xFF])
