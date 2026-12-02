extends Control
## Top-down map, OSM style: land-use colours, all streets in grey, water in blue, the ride
## route in white, rider dots on top. Static layers are drawn once (child control); only the
## rider dots redraw each frame.

var route_xz := PackedVector2Array()
var rider_xz: Array = []       # Array of Vector2
var rider_colors: Array = []   # Array of Color
var _min := Vector2.ZERO
var _scale := 1.0
var _offset := Vector2.ZERO

var _bg_tex: Texture2D
var _bg_rect := Rect2()        # world metres covered by _bg_tex
var _roads: Array = []         # [PackedVector2Array, width_px, Color]
var _water: Array = []         # PackedVector2Array polygons
var _rivers: Array = []        # [PackedVector2Array, width_px]
var _static: Control
var _dots: Control
var _vp: SubViewport      # the static map is rendered once into this, then shown as a picture
var _vp_view: TextureRect


func _ready() -> void:
	clip_contents = true
	# Drawing thousands of street polylines every frame cost thousands of draw calls (bad on
	# phones). Render them once into a texture and display that instead.
	_vp = SubViewport.new()
	_vp.transparent_bg = true
	_vp.disable_3d = true
	_vp.render_target_update_mode = SubViewport.UPDATE_ONCE
	add_child(_vp)
	_static = Control.new()
	_static.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_vp.add_child(_static)
	_static.draw.connect(_draw_static)
	_vp_view = TextureRect.new()
	_vp_view.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_vp_view.texture = _vp.get_texture()
	add_child(_vp_view)
	_dots = Control.new()
	_dots.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_dots)
	_dots.draw.connect(_draw_dots)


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
	_refresh()


## OSM worlds: ground colour texture + streets + water.
func set_layers(bg: Texture2D, bg_rect: Rect2, roads: Array, water: Array, rivers: Array) -> void:
	_bg_tex = bg
	_bg_rect = bg_rect
	_roads.clear()
	for r in roads:
		var w: float = r["w"]
		var line := PackedVector2Array()
		for p in r["pts"]:
			line.append(Vector2(p[0], p[2]))
		var major := w >= 8.5
		_roads.append([line, 2.4 if major else (1.4 if w >= 5.0 else 0.8),
				Color(0.78, 0.76, 0.70) if major else (Color(0.55, 0.55, 0.55) if w >= 5.0 else Color(0.45, 0.45, 0.45))])
	_water = water
	_rivers = rivers
	_refresh()


func _refresh() -> void:
	if _static:
		_vp.size = Vector2i(size)
		_static.size = size
		_vp_view.size = size
		_dots.size = size
		_static.queue_redraw()
		_vp.render_target_update_mode = SubViewport.UPDATE_ONCE
		_dots.queue_redraw()


func _map(p: Vector2) -> Vector2:
	return _offset + (p - _min) * _scale


func _draw() -> void:
	draw_rect(Rect2(Vector2.ZERO, size), Color(0.05, 0.08, 0.12, 0.62))


func _draw_static() -> void:
	if route_xz.size() < 2:
		return
	if _bg_tex != null:
		# world rect visible in this control -> source rect in the texture
		var w0 := _min - _offset / _scale
		var wsz := size / _scale
		var tsz := Vector2(_bg_tex.get_width(), _bg_tex.get_height())
		var src := Rect2((w0 - _bg_rect.position) / _bg_rect.size * tsz, wsz / _bg_rect.size * tsz)
		_static.draw_texture_rect_region(_bg_tex, Rect2(Vector2.ZERO, size), src, Color(1, 1, 1, 0.9))
	for poly in _water:
		var pts := PackedVector2Array()
		for p in poly:
			pts.append(_map(p))
		if pts.size() >= 3 and not Geometry2D.triangulate_polygon(pts).is_empty():
			_static.draw_colored_polygon(pts, Color(0.36, 0.58, 0.80))
	for rv in _rivers:
		var line := PackedVector2Array()
		for p in rv[0]:
			line.append(_map(p))
		if line.size() >= 2:
			_static.draw_polyline(line, Color(0.36, 0.58, 0.80), maxf(1.0, float(rv[1]) * _scale), true)
	for r in _roads:
		var line := PackedVector2Array()
		for p in r[0]:
			line.append(_map(p))
		if line.size() >= 2:
			_static.draw_polyline(line, r[2], r[1], true)
	var pts := PackedVector2Array()
	for i in range(0, route_xz.size(), 4):
		pts.append(_map(route_xz[i]))
	pts.append(pts[0])
	_static.draw_polyline(pts, Color(0, 0, 0, 0.5), 6.0, true)
	_static.draw_polyline(pts, Color(0.97, 0.97, 1.0, 0.95), 3.0, true)
	_static.draw_circle(_map(route_xz[0]), 5.0, Color(1.0, 0.55, 0.1))


func _draw_dots() -> void:
	for i in rider_xz.size():
		var p := _map(rider_xz[i])
		_dots.draw_circle(p, 6.5 if i == 0 else 4.5, Color(0, 0, 0, 0.6))
		_dots.draw_circle(p, 5.0 if i == 0 else 3.4, rider_colors[i])


func redraw_dots() -> void:
	if _dots:
		_dots.queue_redraw()
