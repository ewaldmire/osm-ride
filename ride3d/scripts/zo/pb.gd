extends RefCounted
## Minimal protocol-buffers encoding/decoding - just what the zoffline protocol needs.
## Values are written/read by field number; decode() returns {field: [values...]} where a
## value is an int (varint/fixed64), a PackedByteArray (length-delimited or fixed32).

const MASK57 := 0x01FFFFFFFFFFFFFF


static func varint(v: int) -> PackedByteArray:
	var out := PackedByteArray()
	for i in 10:   # negative numbers take all 10 bytes (64-bit two's complement)
		var b := v & 0x7F
		v = (v >> 7) & MASK57
		if v == 0:
			out.append(b)
			break
		out.append(b | 0x80)
	return out


static func w_varint(buf: PackedByteArray, field: int, v: int) -> void:
	buf.append_array(varint(field << 3))
	buf.append_array(varint(v))


static func w_bytes(buf: PackedByteArray, field: int, data: PackedByteArray) -> void:
	buf.append_array(varint((field << 3) | 2))
	buf.append_array(varint(data.size()))
	buf.append_array(data)


static func w_string(buf: PackedByteArray, field: int, s: String) -> void:
	w_bytes(buf, field, s.to_utf8_buffer())


static func w_float(buf: PackedByteArray, field: int, f: float) -> void:
	buf.append_array(varint((field << 3) | 5))
	var b := PackedByteArray()
	b.resize(4)
	b.encode_float(0, f)
	buf.append_array(b)


static func decode(data: PackedByteArray) -> Dictionary:
	var out := {}
	var i := 0
	var n := data.size()
	while i < n:
		var r := _read_varint(data, i)
		i = r[1]
		var key: int = r[0]
		var field := key >> 3
		var wire := key & 7
		var val
		match wire:
			0:
				r = _read_varint(data, i)
				val = r[0]
				i = r[1]
			1:
				val = data.decode_s64(i)
				i += 8
			2:
				r = _read_varint(data, i)
				var length: int = r[0]
				i = r[1]
				val = data.slice(i, i + length)
				i += length
			5:
				val = data.slice(i, i + 4)
				i += 4
			_:
				return out   # groups/unknown: stop rather than misparse
		if not out.has(field):
			out[field] = []
		out[field].append(val)
	return out


static func _read_varint(data: PackedByteArray, i: int) -> Array:
	var v := 0
	var shift := 0
	while i < data.size():
		var b := data[i]
		i += 1
		v |= (b & 0x7F) << shift
		if b < 0x80:
			break
		shift += 7
	return [v, i]


static func get_int(d: Dictionary, field: int, default := 0) -> int:
	return int(d[field][0]) if d.has(field) and d[field][0] is int else default


## int32 fields arrive as 64-bit varints; fold back to a signed 32-bit value.
static func get_int32(d: Dictionary, field: int, default := 0) -> int:
	var v := get_int(d, field, default)
	v &= 0xFFFFFFFF
	return v - 0x100000000 if v >= 0x80000000 else v


static func get_bytes(d: Dictionary, field: int) -> PackedByteArray:
	return d[field][0] if d.has(field) and d[field][0] is PackedByteArray else PackedByteArray()


static func get_all(d: Dictionary, field: int) -> Array:
	return d.get(field, [])


static func get_float(d: Dictionary, field: int, default := 0.0) -> float:
	var b := get_bytes(d, field)
	return b.decode_float(0) if b.size() == 4 else default


static func get_string(d: Dictionary, field: int) -> String:
	return get_bytes(d, field).get_string_from_utf8()
