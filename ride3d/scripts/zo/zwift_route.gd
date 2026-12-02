extends RefCounted
## A real Zwift route recorded from your own ride (data/zwift_route.json, or
## worlds/<name>/zwift_route.json from tools/import_zwift_ride.sh): zoffline-unit positions
## plus the road-relative fields the real Zwift client uses to draw other riders.
## GDScript port of linux-client's XyzRoute (same non-uniform Catmull-Rom interpolation -
## plain linear interpolation cut bends and put riders over water).

var route_id := 0
var lap_segment_id := 0
var total := 0.0
var d := PackedFloat64Array()
var x := PackedFloat64Array()
var y := PackedFloat64Array()
var z := PackedFloat64Array()
var rt := PackedInt64Array()
var rp := PackedInt64Array()
var f19 := PackedInt64Array()
var aux3 := PackedInt64Array()
var hd := PackedInt64Array()


static func load_from(path: String):
	if not FileAccess.file_exists(path):
		return null
	var j = JSON.parse_string(FileAccess.get_file_as_string(path))
	if typeof(j) != TYPE_DICTIONARY:
		return null
	var r = load("res://scripts/zo/zwift_route.gd").new()
	r.route_id = int(j.get("route_id", 0))
	r.lap_segment_id = int(j["lap_segment_id"]) if j.get("lap_segment_id") != null else 0
	var last := -1.0
	for s in j["samples"]:
		var dist := float(s["distance"])
		if dist <= last:
			continue
		last = dist
		r.d.append(dist)
		r.x.append(float(s["x"]))
		r.y.append(float(s["y_altitude"]))
		r.z.append(float(s["z"]))
		r.rt.append(int(s["roadTime"]))
		r.rp.append(int(s["roadPosition"]))
		r.f19.append(int(s["f19"]))
		r.aux3.append(int(s["aux3"]))
		r.hd.append(int(s.get("heading", 0)))
	r.total = r.d[r.d.size() - 1]
	return r


static func _cr(p0: float, p1: float, p2: float, p3: float, t0: float, t1: float, t2: float, t3: float, t: float) -> float:
	var a1 := p0 * (t1 - t) / (t1 - t0) + p1 * (t - t0) / (t1 - t0)
	var a2 := p1 * (t2 - t) / (t2 - t1) + p2 * (t - t1) / (t2 - t1)
	var a3 := p2 * (t3 - t) / (t3 - t2) + p3 * (t - t2) / (t3 - t2)
	var b1 := a1 * (t2 - t) / (t2 - t0) + a2 * (t - t0) / (t2 - t0)
	var b2 := a2 * (t3 - t) / (t3 - t1) + a3 * (t - t1) / (t3 - t1)
	return b1 * (t2 - t) / (t2 - t1) + b2 * (t - t1) / (t2 - t1)


## Everything a PlayerState needs at this distance along the route.
func state_at(distance_m: float) -> Dictionary:
	var n := d.size()
	var dd := fposmod(distance_m, total)
	var i := d.bsearch(dd)
	i = clampi(i, 1, n - 1)
	var d1 := d[i - 1]
	var d2 := d[i]
	var t := 0.0 if d2 == d1 else (dd - d1) / (d2 - d1)
	var i0 := posmod(i - 2, n)
	var i3 := (i + 1) % n
	var d0 := d[i0] - (total if i - 2 < 0 else 0.0)
	var d3 := d[i3] + (total if i + 1 >= n else 0.0)
	var px: float
	var py: float
	var pz: float
	if d1 == d0 or d3 == d2 or d2 == d1:
		px = lerpf(x[i - 1], x[i], t)
		py = lerpf(y[i - 1], y[i], t)
		pz = lerpf(z[i - 1], z[i], t)
	else:
		px = _cr(x[i0], x[i - 1], x[i], x[i3], d0, d1, d2, d3, dd)
		py = _cr(y[i0], y[i - 1], y[i], y[i3], d0, d1, d2, d3, dd)
		pz = _cr(z[i0], z[i - 1], z[i], z[i3], d0, d1, d2, d3, dd)
	var near := i - 1 if t < 0.5 else i
	# roadTime wraps once per lap (~1,000,000 -> 0): interpolate except across the wrap
	var road_time: int = rt[near]
	if absi(rt[i] - rt[i - 1]) < 100000:
		road_time = int(round(lerpf(rt[i - 1], rt[i], t)))
	var heading: int = hd[near]
	if absi(hd[i] - hd[i - 1]) < 3000000:
		heading = int(round(lerpf(hd[i - 1], hd[i], t)))
	return {"x": px, "y": py, "z": pz, "roadTime": road_time,
		"roadPosition": int(round(lerpf(rp[i - 1], rp[i], t))),
		"f19": f19[near], "aux3": aux3[near], "heading": heading}
