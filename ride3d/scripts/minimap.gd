extends Control
## Top-down route map with rider dots. Points are route x/z in metres.

var route_xz := PackedVector2Array()
var rider_xz: Array = []       # Array of Vector2
var rider_colors: Array = []   # Array of Color
var _min := Vector2.ZERO
var _scale := 1.0
var _offset := Vector2.ZERO


func set_route(pts: PackedVector2Array) -> void:
	route_xz = pts
	var lo := Vector2(INF, INF)
	var hi := Vector2(-INF, -INF)
	for p in pts:
		lo = Vector2(minf(lo.x, p.x), minf(lo.y, p.y))
		hi = Vector2(maxf(hi.x, p.x), maxf(hi.y, p.y))
	_min = lo
	var span := hi - lo
	var pad := 14.0
	_scale = minf((size.x - pad * 2) / span.x, (size.y - pad * 2) / span.y)
	_offset = Vector2(pad, pad) + ((size - Vector2(pad, pad) * 2) - span * _scale) * 0.5
	queue_redraw()


func _map(p: Vector2) -> Vector2:
	return _offset + (p - _min) * _scale


func _draw() -> void:
	draw_rect(Rect2(Vector2.ZERO, size), Color(0.05, 0.08, 0.12, 0.62))
	if route_xz.size() < 2:
		return
	var pts := PackedVector2Array()
	for i in range(0, route_xz.size(), 4):
		pts.append(_map(route_xz[i]))
	pts.append(pts[0])
	draw_polyline(pts, Color(0, 0, 0, 0.5), 6.0, true)
	draw_polyline(pts, Color(0.92, 0.92, 0.95, 0.95), 3.0, true)
	var start := _map(route_xz[0])
	draw_circle(start, 5.0, Color(1.0, 0.55, 0.1))
	for i in rider_xz.size():
		var p := _map(rider_xz[i])
		draw_circle(p, 6.5 if i == 0 else 4.5, Color(0, 0, 0, 0.6))
		draw_circle(p, 5.0 if i == 0 else 3.4, rider_colors[i])
