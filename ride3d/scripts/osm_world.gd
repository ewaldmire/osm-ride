extends Node3D
## Builds the meshes for an OpenStreetMap-derived world (see tools/build_osm_world.py):
## streets with curbs, driveways, houses with pitched shingle roofs, flat-roofed larger
## buildings, ponds/streams, a farmland skirt to the horizon and grass along the ride.
## Map data © OpenStreetMap contributors.

const Cyclist = preload("res://scripts/cyclist.gd")

var data: Dictionary
var world_dir := ""
var main: Node3D   # for h_at()

const SIDING := [
	Color(0.90, 0.90, 0.86), Color(0.82, 0.76, 0.62), Color(0.62, 0.64, 0.62), Color(0.55, 0.62, 0.68),
	Color(0.74, 0.66, 0.52), Color(0.60, 0.65, 0.55), Color(0.55, 0.32, 0.26), Color(0.88, 0.84, 0.72),
	Color(0.70, 0.68, 0.64), Color(0.50, 0.30, 0.25), Color(0.80, 0.78, 0.72), Color(0.45, 0.47, 0.50),
]
const ROOFS := [Color(0.24, 0.24, 0.25), Color(0.33, 0.26, 0.21), Color(0.16, 0.16, 0.17), Color(0.36, 0.35, 0.33)]


func build() -> void:
	_skirt()
	_roads()
	_drives()
	_water()
	if not "--no-buildings" in OS.get_cmdline_user_args():
		_buildings()
	if not "--no-grass" in OS.get_cmdline_user_args():
		_grass()


## Same winding fix as main.gd: Godot front faces are clockwise as seen from the normal side.
func _tri(st: SurfaceTool, a: Vector3, b: Vector3, c: Vector3, n: Vector3, ua := Vector2.ZERO, ub := Vector2.ZERO, uc := Vector2.ZERO, col := Color.WHITE) -> void:
	var flip := (b - a).cross(c - a).dot(n) > 0.0
	st.set_color(col)
	st.set_normal(n)
	st.set_uv(ua); st.add_vertex(a)
	if flip:
		st.set_uv(uc); st.add_vertex(c)
		st.set_uv(ub); st.add_vertex(b)
	else:
		st.set_uv(ub); st.add_vertex(b)
		st.set_uv(uc); st.add_vertex(c)


func _quad(st: SurfaceTool, a: Vector3, b: Vector3, c: Vector3, d: Vector3, n: Vector3,
		ua: Vector2, ub: Vector2, uc: Vector2, ud: Vector2, col := Color.WHITE) -> void:
	_tri(st, a, b, c, n, ua, ub, uc, col)
	_tri(st, a, c, d, n, ua, uc, ud, col)


func _mesh(st: SurfaceTool, mat: Material, shadows := true) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	mi.mesh = st.commit()
	mi.material_override = mat
	if not shadows:
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(mi)
	return mi


# ------------------------------------------------------------------------------ ground ---

func _skirt() -> void:
	# Central Illinois: flat harvested fields out to the horizon.
	var plane := PlaneMesh.new()
	plane.size = Vector2(16000, 16000)
	var mat := ShaderMaterial.new()
	mat.shader = load("res://shaders/terrain.gdshader")
	mat.set_shader_parameter("cheap", main.is_mobile)
	mat.set_shader_parameter("use_ground_tex", true)
	mat.set_shader_parameter("ground_rect", Vector4(1e6, 1e6, 1, 1))
	mat.set_shader_parameter("outside_color", Vector3(0.44, 0.38, 0.25))
	var mi := MeshInstance3D.new()
	mi.mesh = plane
	mi.material_override = mat
	mi.position = Vector3(0, float(data["skirt_y"]) - 0.6, 0)
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(mi)


# ------------------------------------------------------------------------------- roads ---

func _ribbon(st: SurfaceTool, pts: Array, w: float, lift: float) -> void:
	var v := 0.0
	var n := pts.size()
	var rights: Array[Vector3] = []
	for i in n:
		var a: Array = pts[maxi(i - 1, 0)]
		var b: Array = pts[mini(i + 1, n - 1)]
		var t := Vector3(b[0] - a[0], 0, b[2] - a[2]).normalized()
		rights.append(t.cross(Vector3.UP).normalized())
	for i in n - 1:
		var p0 := Vector3(pts[i][0], pts[i][1] + lift, pts[i][2])
		var p1 := Vector3(pts[i + 1][0], pts[i + 1][1] + lift, pts[i + 1][2])
		var seg := Vector2(p1.x - p0.x, p1.z - p0.z).length()
		var hw := w * 0.5
		_quad(st, p0 - rights[i] * hw, p0 + rights[i] * hw, p1 + rights[i + 1] * hw, p1 - rights[i + 1] * hw,
				Vector3.UP, Vector2(0, v), Vector2(1, v), Vector2(1, v + seg), Vector2(0, v + seg))
		v += seg


func _road_mat(kind: int, markings: int) -> ShaderMaterial:
	var m := ShaderMaterial.new()
	m.shader = load("res://shaders/road.gdshader")
	m.set_shader_parameter("cheap", main.is_mobile)
	m.set_shader_parameter("surface_kind", kind)
	m.set_shader_parameter("markings", markings)
	return m


func _roads() -> void:
	var plain := SurfaceTool.new()
	plain.begin(Mesh.PRIMITIVE_TRIANGLES)
	var marked := SurfaceTool.new()
	marked.begin(Mesh.PRIMITIVE_TRIANGLES)
	var paths := SurfaceTool.new()
	paths.begin(Mesh.PRIMITIVE_TRIANGLES)
	var parapet := SurfaceTool.new()
	parapet.begin(Mesh.PRIMITIVE_TRIANGLES)
	for rd in data["roads"]:
		var kind: String = rd["kind"]
		var w: float = rd["w"]
		var lift := 0.06 + w * 0.004   # wider roads sit a hair higher so junctions don't z-fight
		if kind in ["cycleway", "track"]:
			_ribbon(paths, rd["pts"], w, 0.05)
		elif int(rd["markings"]) == 1:
			_ribbon(marked, rd["pts"], w, lift)
		else:
			_ribbon(plain, rd["pts"], w, lift)
		if rd["bridge"]:
			var pts: Array = rd["pts"]
			for i in pts.size() - 1:
				var p0 := Vector3(pts[i][0], pts[i][1] + lift, pts[i][2])
				var p1 := Vector3(pts[i + 1][0], pts[i + 1][1] + lift, pts[i + 1][2])
				var r := (p1 - p0).normalized().cross(Vector3.UP).normalized()
				for s: float in [-1.0, 1.0]:
					var a := p0 + r * (w * 0.5 + 0.2) * s
					var b := p1 + r * (w * 0.5 + 0.2) * s
					_quad(parapet, a + Vector3(0, -1.2, 0), b + Vector3(0, -1.2, 0), b + Vector3(0, 0.95, 0), a + Vector3(0, 0.95, 0),
							r * s, Vector2(0, 0), Vector2(1, 0), Vector2(1, 1), Vector2(0, 1))
	_mesh(plain, _road_mat(0, 0), false)
	_mesh(marked, _road_mat(0, 1), false)
	_mesh(paths, _road_mat(0, 0), false)
	var conc := StandardMaterial3D.new()
	conc.albedo_color = Color(0.62, 0.61, 0.58)
	conc.roughness = 0.9
	_mesh(parapet, conc)


func _drives() -> void:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	for d in data.get("drives", []):
		var a := Vector3(d[0], 0, d[1])
		var b := Vector3(d[2], 0, d[3])
		var len := a.distance_to(b)
		var steps := maxi(1, int(len / 2.0))
		var pts := []
		for k in steps + 1:
			var p := a.lerp(b, float(k) / steps)
			pts.append([p.x, main.h_at(p.x, p.z), p.z])
		_ribbon(st, pts, float(d[4]), 0.07)
	for p in data.get("paths", []):
		_ribbon(st, p["pts"], float(p["w"]), 0.05)
	_mesh(st, _road_mat(2, 0), false)


# ------------------------------------------------------------------------------- water ---

func _water() -> void:
	var mat := ShaderMaterial.new()
	mat.shader = load("res://shaders/water_mobile.gdshader" if main.is_mobile else "res://shaders/water.gdshader")
	mat.set_shader_parameter("shallow_color", Color(0.22, 0.38, 0.30))   # prairie pond, not tropical
	mat.set_shader_parameter("deep_color", Color(0.04, 0.12, 0.12))
	for pond in data["water"]:
		var poly := PackedVector2Array()
		for p in pond["pts"]:
			poly.append(Vector2(p[0], p[1]))
		var idx := Geometry2D.triangulate_polygon(poly)
		if idx.is_empty():
			continue
		var st := SurfaceTool.new()
		st.begin(Mesh.PRIMITIVE_TRIANGLES)
		var y: float = pond["level"]
		for k in range(0, idx.size(), 3):
			var a := Vector3(poly[idx[k]].x, y, poly[idx[k]].y)
			var b := Vector3(poly[idx[k + 1]].x, y, poly[idx[k + 1]].y)
			var c := Vector3(poly[idx[k + 2]].x, y, poly[idx[k + 2]].y)
			_tri(st, a, b, c, Vector3.UP)
		_mesh(st, mat, false)
	for rv in data["rivers"]:
		var st := SurfaceTool.new()
		st.begin(Mesh.PRIMITIVE_TRIANGLES)
		_ribbon(st, rv["pts"], float(rv["w"]) + 1.5, 0.0)
		_mesh(st, mat, false)


# --------------------------------------------------------------------------- buildings ---

func _wall_col(b: Dictionary) -> Color:
	var c: Color = SIDING[int(b["color"]) % SIDING.size()]
	c.a = [0.0, 0.5, 1.0][clampi(int(b.get("windows", 1)), 0, 2)]
	return c


func _roof_col(b: Dictionary, shingles: bool) -> Color:
	var c: Color = ROOFS[int(b["color"]) % ROOFS.size()] if shingles else Color(0.55, 0.55, 0.53)
	c.a = 1.0 if shingles else 0.0
	return c


func _buildings() -> void:
	var walls := SurfaceTool.new()
	walls.begin(Mesh.PRIMITIVE_TRIANGLES)
	var roofs := SurfaceTool.new()
	roofs.begin(Mesh.PRIMITIVE_TRIANGLES)
	for b in data["buildings"]:
		if b["type"] == "gable":
			_gable(walls, roofs, b)
		else:
			_flat(walls, roofs, b)
	var wm := ShaderMaterial.new()
	wm.shader = load("res://shaders/building.gdshader")
	var rm := ShaderMaterial.new()
	rm.shader = wm.shader
	rm.set_shader_parameter("is_roof", true)
	_mesh(walls, wm)
	_mesh(roofs, rm)


func _gable(walls: SurfaceTool, roofs: SurfaceTool, b: Dictionary) -> void:
	var c := Vector3(b["c"][0], 0, b["c"][1])
	var ang: float = b["angle"]
	var u := Vector3(cos(ang), 0, sin(ang))     # along the ridge
	var v := Vector3(-sin(ang), 0, cos(ang))    # across
	var L: float = b["size"][0]
	var W: float = b["size"][1]
	var base: float = b["base"]
	var y0 := base - 1.0
	var y1: float = base + float(b["wall"])
	var rh: float = b["roof"]
	var wc := _wall_col(b)
	var corners := [c - u * L / 2 - v * W / 2, c + u * L / 2 - v * W / 2, c + u * L / 2 + v * W / 2, c - u * L / 2 + v * W / 2]
	var along := 0.0
	for k in 4:
		var a: Vector3 = corners[k]
		var e: Vector3 = corners[(k + 1) % 4]
		var len := a.distance_to(e)
		var n := (e - a).normalized().cross(Vector3.UP).normalized()
		if n.dot(a - c) < 0:
			n = -n
		_quad(walls, Vector3(a.x, y0, a.z), Vector3(e.x, y0, e.z), Vector3(e.x, y1, e.z), Vector3(a.x, y1, a.z), n,
				Vector2(along, y0 - base), Vector2(along + len, y0 - base), Vector2(along + len, y1 - base), Vector2(along, y1 - base), wc)
		along += len
	# gable end triangles (short sides, at +/- u)
	for s: float in [-1.0, 1.0]:
		var e := c + u * L / 2 * s
		var n := u * s
		var p1 := e - v * W / 2
		var p2 := e + v * W / 2
		var gc := wc
		gc.a = 0.0
		_tri(walls, Vector3(p1.x, y1, p1.z), Vector3(p2.x, y1, p2.z), Vector3(e.x, y1 + rh, e.z), n,
				Vector2(0, y1 - base), Vector2(W, y1 - base), Vector2(W / 2, y1 + rh - base), gc)
	# roof planes with overhang
	var oh := 0.45
	var slope := rh / (W / 2)
	var rc := _roof_col(b, true)
	for s: float in [-1.0, 1.0]:
		var eave := c + v * (W / 2 + oh) * s
		var ey := y1 - oh * slope
		var a := eave - u * (L / 2 + oh)
		var e := eave + u * (L / 2 + oh)
		var ra := c - u * (L / 2 + oh)
		var re := c + u * (L / 2 + oh)
		var A := Vector3(a.x, ey, a.z)
		var E := Vector3(e.x, ey, e.z)
		var RE := Vector3(re.x, y1 + rh + 0.05, re.z)
		var RA := Vector3(ra.x, y1 + rh + 0.05, ra.z)
		var n := (E - A).cross(RA - A).normalized()
		if n.y < 0:
			n = -n
		var slen := A.distance_to(RA)
		_quad(roofs, A, E, RE, RA, n, Vector2(0, slen), Vector2(L + 2 * oh, slen), Vector2(L + 2 * oh, 0), Vector2(0, 0), rc)


func _flat(walls: SurfaceTool, roofs: SurfaceTool, b: Dictionary) -> void:
	var base: float = b["base"]
	var y0 := base - 1.0
	var y1: float = base + float(b["wall"])
	var wc := _wall_col(b)
	var pts: Array = b["pts"]
	var poly := PackedVector2Array()
	var cen := Vector2.ZERO
	for p in pts:
		poly.append(Vector2(p[0], p[1]))
		cen += Vector2(p[0], p[1])
	cen /= pts.size()
	var along := 0.0
	for k in poly.size():
		var a := poly[k]
		var e := poly[(k + 1) % poly.size()]
		var len := a.distance_to(e)
		var d := (e - a).normalized()
		var n := Vector3(d.y, 0, -d.x)
		if n.dot(Vector3(a.x - cen.x, 0, a.y - cen.y)) < 0:
			n = -n
		_quad(walls, Vector3(a.x, y0, a.y), Vector3(e.x, y0, e.y), Vector3(e.x, y1, e.y), Vector3(a.x, y1, a.y), n,
				Vector2(along, y0 - base), Vector2(along + len, y0 - base), Vector2(along + len, y1 - base), Vector2(along, y1 - base), wc)
		along += len
	var idx := Geometry2D.triangulate_polygon(poly)
	var rc := _roof_col(b, false)
	for k in range(0, idx.size(), 3):
		var A := poly[idx[k]]
		var B := poly[idx[k + 1]]
		var C := poly[idx[k + 2]]
		_tri(roofs, Vector3(A.x, y1, A.y), Vector3(B.x, y1, B.y), Vector3(C.x, y1, C.y), Vector3.UP,
				A, B, C, rc)


# ------------------------------------------------------------------------------- grass ---

func _grass() -> void:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var g := RandomNumberGenerator.new()
	g.seed = 5
	for b in 9:
		var yaw := g.randf() * TAU
		var off := Vector3(g.randf_range(-0.2, 0.2), 0, g.randf_range(-0.2, 0.2))
		var hgt := g.randf_range(0.08, 0.18)   # mown suburban lawn, not prairie
		var lean := Vector3(g.randf_range(-0.06, 0.06), 0, g.randf_range(-0.06, 0.06))
		var side := Vector3(cos(yaw), 0, sin(yaw)) * 0.02
		var n := side.cross(Vector3.UP).normalized()
		st.set_normal(n); st.set_uv(Vector2(0, 0)); st.add_vertex(off - side)
		st.set_normal(n); st.set_uv(Vector2(1, 0)); st.add_vertex(off + side)
		st.set_normal(n); st.set_uv(Vector2(0.5, 1)); st.add_vertex(off + lean + Vector3(0, hgt, 0))
	var blade := st.commit()
	var mat := ShaderMaterial.new()
	mat.shader = load("res://shaders/grass.gdshader")
	var cells := {}
	var step := 3 if main.is_mobile else 1
	var gi := -1
	for p in data["grass"]:
		gi += 1
		if gi % step != 0:
			continue
		var key := Vector2i(int(floor(p[0] / 80.0)), int(floor(p[2] / 80.0)))
		if not cells.has(key):
			cells[key] = []
		cells[key].append(p)
	for key in cells:
		var xfs := []
		var cus := []
		for p in cells[key]:
			var s: float = p[3]
			xfs.append(Transform3D(Basis(Vector3.UP, g.randf() * TAU).scaled(Vector3(s, s, s)), Vector3(p[0], p[1], p[2])))
			cus.append(Color(0.3 + g.randf() * 0.5, 0.0, 0, 0))
		var mmi: MultiMeshInstance3D = main._multimesh(blade, mat, xfs, cus)
		mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		mmi.visibility_range_end = 160.0
