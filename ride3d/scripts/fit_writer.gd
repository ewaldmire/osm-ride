extends RefCounted
## Minimal FIT activity file writer (Garmin's FIT protocol, the format Strava/Garmin/zoffline
## take for rides): file_id, one record per sample, one lap, one session, one activity.
## Virtual ride, no GPS.

const FIT_EPOCH := 631065600   # 1989-12-31T00:00:00Z in unix seconds
const CRC_TABLE := [0x0000, 0xCC01, 0xD801, 0x1400, 0xF001, 0x3C00, 0x2800, 0xE401,
	0xA001, 0x6C00, 0x7800, 0xB401, 0x5000, 0x9C01, 0x8801, 0x4400]

# base types
const ENUM := 0x00
const U8 := 0x02
const U16 := 0x84
const U32 := 0x86
const U32Z := 0x8C
const S32 := 0x85

const SIZES := {ENUM: 1, U8: 1, U16: 2, U32: 4, U32Z: 4, S32: 4}
const SEMICIRCLES := 2147483648.0 / 180.0

var _data := PackedByteArray()
var _defs := {}   # local type -> [[field_num, base_type], ...]


static func crc16(bytes: PackedByteArray, crc := 0) -> int:
	for b in bytes:
		var t: int = CRC_TABLE[crc & 0xF]
		crc = (crc >> 4) & 0x0FFF
		crc = crc ^ t ^ CRC_TABLE[b & 0xF]
		t = CRC_TABLE[crc & 0xF]
		crc = (crc >> 4) & 0x0FFF
		crc = crc ^ t ^ CRC_TABLE[(b >> 4) & 0xF]
	return crc


static func fit_time(unix: float) -> int:
	return int(unix) - FIT_EPOCH


func _define(local: int, global_num: int, fields: Array) -> void:
	_data.append(0x40 | local)
	_data.append(0)       # reserved
	_data.append(0)       # little endian
	_put(global_num, 2)
	_data.append(fields.size())
	for f in fields:
		_data.append(f[0])
		_data.append(SIZES[f[1]])
		_data.append(f[1])
	_defs[local] = fields


func _put(v: int, size: int) -> void:
	for i in size:
		_data.append((v >> (8 * i)) & 0xFF)


func _message(local: int, values: Array) -> void:
	var fields: Array = _defs[local]
	_data.append(local)
	for i in fields.size():
		var bt: int = fields[i][1]
		var size: int = SIZES[bt]
		var v: int
		if bt == S32:
			v = clampi(int(values[i]), -2147483647, 2147483647)   # 0x7FFFFFFF+1 means "invalid"
		else:
			v = clampi(int(values[i]), 0, (1 << (8 * size)) - 2)   # all-ones means "invalid"
		_put(v, size)


## samples: Array of {t (unix s), dist (m), speed (m/s), power (W), cadence (rpm), alt (m)}
## summary: {start (unix s), end (unix s), moving_s, dist, avg_speed, max_speed, avg_power,
##           max_power, avg_cadence, ascent}
func build(samples: Array, summary: Dictionary) -> PackedByteArray:
	_data.clear()
	var start := fit_time(summary["start"])
	var stop := fit_time(summary["end"])
	var elapsed_ms := int((float(summary["end"]) - float(summary["start"])) * 1000.0)
	var timer_ms := int(float(summary["moving_s"]) * 1000.0)
	# file_id: activity, manufacturer "development"
	_define(0, 0, [[0, ENUM], [1, U16], [2, U16], [3, U32Z], [4, U32]])
	_message(0, [4, 255, 0, 1, start])
	# event: timer start
	_define(1, 21, [[253, U32], [0, ENUM], [1, ENUM]])
	_message(1, [start, 0, 0])
	# records
	var has_pos: bool = not samples.is_empty() and (samples[0] as Dictionary).has("lat")
	var has_hr := false
	for s in samples:
		if int(s.get("hr", 0)) > 0:
			has_hr = true
			break
	var rec_fields := [[253, U32], [5, U32], [6, U16], [7, U16], [4, U8], [2, U16]]
	if has_pos:
		rec_fields += [[0, S32], [1, S32]]
	if has_hr:
		rec_fields += [[3, U8]]
	_define(2, 20, rec_fields)
	for s in samples:
		var vals := [fit_time(s["t"]), roundi(float(s["dist"]) * 100.0), roundi(float(s["speed"]) * 1000.0),
			roundi(float(s["power"])), roundi(float(s["cadence"])), roundi((float(s["alt"]) + 500.0) * 5.0)]
		if has_pos:
			vals += [roundi(float(s["lat"]) * SEMICIRCLES), roundi(float(s["lon"]) * SEMICIRCLES)]
		if has_hr:
			vals.append(clampi(int(s.get("hr", 0)), 0, 254))
		_message(2, vals)
	_message(1, [stop, 0, 4])   # timer stop_all
	# lap
	_define(3, 19, [[253, U32], [2, U32], [7, U32], [8, U32], [9, U32], [0, ENUM], [1, ENUM],
		[19, U16], [20, U16], [25, ENUM], [39, ENUM]])
	_message(3, [stop, start, elapsed_ms, timer_ms, roundi(float(summary["dist"]) * 100.0), 9, 1,
		roundi(float(summary["avg_power"])), roundi(float(summary["max_power"])), 2, 58])
	# session (cycling / virtual activity)
	_define(4, 18, [[253, U32], [2, U32], [7, U32], [8, U32], [9, U32], [0, ENUM], [1, ENUM],
		[5, ENUM], [6, ENUM], [14, U16], [15, U16], [20, U16], [21, U16], [18, U8], [22, U16],
		[25, U16], [26, U16]])
	_message(4, [stop, start, elapsed_ms, timer_ms, roundi(float(summary["dist"]) * 100.0), 8, 1, 2, 58,
		roundi(float(summary["avg_speed"]) * 1000.0), roundi(float(summary["max_speed"]) * 1000.0),
		roundi(float(summary["avg_power"])), roundi(float(summary["max_power"])),
		roundi(float(summary["avg_cadence"])), roundi(float(summary["ascent"])), 0, 1])
	# activity
	var tz_offset := int(Time.get_time_zone_from_system().get("bias", 0)) * 60
	_define(5, 34, [[253, U32], [0, U32], [1, U16], [2, ENUM], [3, ENUM], [4, ENUM], [5, U32]])
	_message(5, [stop, timer_ms, 1, 0, 26, 1, stop + tz_offset])
	# header + CRC
	var head := PackedByteArray([14, 0x20])
	var tmp := _data
	_data = PackedByteArray()
	_put(2132, 2)
	_put(tmp.size(), 4)
	head.append_array(_data)
	head.append_array(".FIT".to_ascii_buffer())
	var hcrc := crc16(head)
	head.append(hcrc & 0xFF)
	head.append((hcrc >> 8) & 0xFF)
	var out := head + tmp
	var c := crc16(out)
	out.append(c & 0xFF)
	out.append((c >> 8) & 0xFF)
	_data = tmp
	return out
