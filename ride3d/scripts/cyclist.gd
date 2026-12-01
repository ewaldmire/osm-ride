extends Node3D

## A procedurally built road bike and rider. Local space: -Z forward, +Y up, origin on the
## road surface under the bottom bracket. Legs and arms are solved every frame with two-bone
## IK so the feet stay on the pedals and the hands stay on the hoods.
##
## Body parts are lofted meshes (elliptical cross-sections along a spine) rather than
## primitives, so the torso, thighs, calves and forearms have real shape. Kit colours are
## painted per vertex: bib shorts, leg grippers, jersey side panels, zip, chest band, sleeves.

var jersey := Color(0.10, 0.35, 0.85)
var jersey_accent := Color(0.95, 0.95, 0.95)
var frame_color := Color(0.75, 0.08, 0.08)
var helmet_color := Color(0.95, 0.95, 0.95)
var skin := Color(0.80, 0.60, 0.47)
var shorts := Color(0.04, 0.04, 0.05)
var shoe_color := Color(0.95, 0.95, 0.95)
var display_name := ""

var speed := 9.0      # m/s, drives wheel spin
var cadence := 88.0   # rpm, drives the cranks
var crank := 0.0

const WHEEL_R := 0.34
const BB := Vector3(0.0, 0.27, 0.06)
const CRANK_L := 0.1725
const REAR := Vector3(0.0, WHEEL_R, 0.48)
const FRONT := Vector3(0.0, WHEEL_R, -0.52)
const SEAT_CLUSTER := Vector3(0.0, 0.80, 0.24)
const HEAD_TOP := Vector3(0.0, 0.87, -0.41)
const HEAD_BOT := Vector3(0.0, 0.70, -0.45)
const BAR := Vector3(0.0, 0.93, -0.50)
const HIP_C := Vector3(0.0, 0.99, 0.31)
const PELVIS := Vector3(0.0, 1.0, 0.30)
const SHOULDER_C := Vector3(0.0, 1.37, -0.16)
const HAND_Y := 0.945
const HAND_Z := -0.585
const THIGH := 0.46
const SHIN := 0.45
const UPPER_ARM := 0.30
const FOREARM := 0.29
const TORSO_LEN := 0.60

var _wheels: Array[Node3D] = []
var _legs: Array = []
var _arms: Array = []
var _cranks: Array = []
var _pedals: Array = []
var _torso: MeshInstance3D
var _neck: MeshInstance3D
var _head: Node3D
var _chain: Array = []


# ------------------------------------------------------------------------------ helpers ---

static func orient(n: Node3D, a: Vector3, b: Vector3, sx := 1.0, sz := 1.0) -> void:
	var y := b - a
	var l := y.length()
	if l < 1e-5:
		return
	y /= l
	var x := y.cross(Vector3(0, 0, -1))
	if x.length() < 0.01:
		x = y.cross(Vector3(1, 0, 0))
	x = x.normalized()
	var z := x.cross(y)
	n.transform = Transform3D(Basis(x * sx, y, z * sz), (a + b) * 0.5)


## Like orient(), but keeps local +X on the bike's lateral axis (for shoes, saddle, bars).
static func orient_lateral(n: Node3D, a: Vector3, b: Vector3) -> void:
	var y := (b - a).normalized()
	var x := Vector3(1, 0, 0)
	x = (x - y * x.dot(y)).normalized()
	var z := x.cross(y)
	n.transform = Transform3D(Basis(x, y, z), (a + b) * 0.5)


static func ik(a: Vector3, c: Vector3, l1: float, l2: float, hint: Vector3) -> Vector3:
	var d := clampf(a.distance_to(c), absf(l1 - l2) + 0.001, l1 + l2 - 0.001)
	var dir := (c - a).normalized()
	var cos_a := (l1 * l1 + d * d - l2 * l2) / (2.0 * l1 * d)
	var sin_a := sqrt(maxf(0.0, 1.0 - cos_a * cos_a))
	var perp := (hint - dir * hint.dot(dir)).normalized()
	return a + dir * cos_a * l1 + perp * sin_a * l1


## Lofted mesh along local +Y. Each section: [y, rx, rz, ox, oz, color_fn_or_color].
## The mesh is centred on y = 0 when `length` > 0 (sections given as 0..1 fractions of it),
## so it can be placed with orient(a, b). Local +Z is "front" (anterior).
static func loft(sections: Array, length: float, segs := 20, cap := true) -> ArrayMesh:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var rings := sections.size()
	for r in rings:
		var s: Array = sections[r]
		var y: float = (float(s[0]) - 0.5) * length if length > 0.0 else float(s[0])
		for k in segs + 1:
			var th := TAU * float(k) / segs
			var col: Color
			if s[5] is Callable:
				col = (s[5] as Callable).call(th)
			else:
				col = s[5]
			st.set_color(col)
			st.set_uv(Vector2(float(k) / segs, float(r) / (rings - 1)))
			st.add_vertex(Vector3(float(s[3]) + float(s[1]) * sin(th), y, float(s[4]) + float(s[2]) * cos(th)))
	for r in rings - 1:
		for k in segs:
			var a := r * (segs + 1) + k
			var b := a + 1
			var c := a + segs + 1
			var d := c + 1
			st.add_index(a); st.add_index(b); st.add_index(c)
			st.add_index(b); st.add_index(d); st.add_index(c)
	if cap:
		for end: int in [0, rings - 1]:
			var s: Array = sections[end]
			var y: float = (float(s[0]) - 0.5) * length if length > 0.0 else float(s[0])
			var ci := rings * (segs + 1) + (0 if end == 0 else 1)
			var col: Color = s[5] if not (s[5] is Callable) else (s[5] as Callable).call(0.0)
			st.set_color(col)
			st.set_uv(Vector2(0.5, 0.0 if end == 0 else 1.0))
			st.add_vertex(Vector3(float(s[3]), y, float(s[4])))
			for k in segs:
				var a := end * (segs + 1) + k
				if end == 0:
					st.add_index(ci); st.add_index(a + 1); st.add_index(a)
				else:
					st.add_index(ci); st.add_index(a); st.add_index(a + 1)
	st.generate_normals()
	return st.commit()


## Tube swept along a polyline (bars, chain stays...).
static func sweep(path: Array, radius: float, segs := 10) -> ArrayMesh:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var n := path.size()
	for i in n:
		var p: Vector3 = path[i]
		var t: Vector3 = ((path[mini(i + 1, n - 1)] as Vector3) - (path[maxi(i - 1, 0)] as Vector3)).normalized()
		var side := Vector3(1, 0, 0) if absf(t.x) < 0.9 else Vector3(0, 1, 0)
		var u := t.cross(side).normalized()
		var v := t.cross(u).normalized()
		for k in segs + 1:
			var th := TAU * float(k) / segs
			st.set_uv(Vector2(float(k) / segs, float(i) / (n - 1)))
			st.add_vertex(p + (u * cos(th) + v * sin(th)) * radius)
	for i in n - 1:
		for k in segs:
			var a := i * (segs + 1) + k
			var b := a + 1
			var c := a + segs + 1
			var d := c + 1
			st.add_index(a); st.add_index(c); st.add_index(b)
			st.add_index(b); st.add_index(c); st.add_index(d)
	st.generate_normals()
	return st.commit()


func _mat(c: Color, rough := 0.6, metal := 0.0) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_color = c
	m.roughness = rough
	m.metallic = metal
	m.cull_mode = BaseMaterial3D.CULL_DISABLED
	return m


func _kit_mat() -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.vertex_color_use_as_albedo = true
	m.roughness = 0.62
	m.rim_enabled = true      # fabric sheen
	m.rim = 0.25
	m.rim_tint = 0.6
	m.cull_mode = BaseMaterial3D.CULL_DISABLED
	return m


func _mi(mesh: Mesh, mat: Material, parent: Node3D = self) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	mi.mesh = mesh
	mi.material_override = mat
	parent.add_child(mi)
	return mi


func _tube(a: Vector3, b: Vector3, r: float, mat: Material, parent: Node3D = self, aero := 1.0, r_top := -1.0) -> MeshInstance3D:
	var c := CylinderMesh.new()
	c.top_radius = r if r_top < 0 else r_top
	c.bottom_radius = r
	c.height = a.distance_to(b)
	c.radial_segments = 14
	c.rings = 1
	var mi := _mi(c, mat, parent)
	orient(mi, a, b, 1.0 / aero, aero)
	return mi


func _sphere(r: float, mat: Material, parent: Node3D = self) -> MeshInstance3D:
	var s := SphereMesh.new()
	s.radius = r
	s.height = r * 2.0
	s.radial_segments = 16
	s.rings = 8
	return _mi(s, mat, parent)


# ---------------------------------------------------------------------------- build ---

func _ready() -> void:
	var m_frame := _mat(frame_color, 0.22, 0.5)
	m_frame.clearcoat_enabled = true
	m_frame.clearcoat = 0.8
	var m_carbon := _mat(Color(0.05, 0.05, 0.06), 0.3, 0.25)
	var m_rubber := _mat(Color(0.045, 0.045, 0.045), 0.92)
	var m_tire := _mat(Color(0.06, 0.06, 0.06), 0.85)
	var m_alu := _mat(Color(0.75, 0.75, 0.77), 0.28, 0.9)
	var m_chain := _mat(Color(0.35, 0.35, 0.37), 0.4, 0.9)
	var m_skin := _mat(skin, 0.5)
	m_skin.subsurf_scatter_enabled = RenderingServer.get_current_rendering_method() == "forward_plus"
	m_skin.subsurf_scatter_strength = 0.4
	var m_kit := _kit_mat()
	var m_helmet := _mat(helmet_color, 0.25, 0.05)
	m_helmet.clearcoat_enabled = true
	m_helmet.clearcoat = 0.5
	var m_glass := _mat(Color(0.03, 0.03, 0.04), 0.05, 0.85)
	var m_shoe := StandardMaterial3D.new()
	m_shoe.vertex_color_use_as_albedo = true
	m_shoe.roughness = 0.35
	m_shoe.cull_mode = BaseMaterial3D.CULL_DISABLED

	_build_wheels(m_tire, m_carbon, m_alu)
	_build_frame(m_frame, m_carbon, m_alu, m_rubber)
	_build_drivetrain(m_alu, m_carbon, m_chain)
	_build_rider(m_kit, m_skin, m_helmet, m_glass, m_shoe, m_rubber)

	if display_name != "":
		var tag := Label3D.new()
		tag.text = display_name
		tag.billboard = BaseMaterial3D.BILLBOARD_ENABLED
		tag.font_size = 30
		tag.outline_size = 8
		tag.pixel_size = 0.0028
		tag.position = Vector3(0, 1.95, 0)
		tag.modulate = Color(1, 1, 1, 0.95)
		add_child(tag)

	_pose(0.0)


func _build_wheels(m_tire: Material, m_carbon: Material, m_alu: Material) -> void:
	for axle in [REAR, FRONT]:
		var w := Node3D.new()
		w.position = axle
		add_child(w)
		var tire := TorusMesh.new()
		tire.inner_radius = 0.313
		tire.outer_radius = 0.341
		tire.rings = 64
		tire.ring_segments = 12
		_mi(tire, m_tire, w).rotation_degrees = Vector3(0, 0, 90)
		# deep-section rim: a short wide cylinder ring
		var rim := TorusMesh.new()
		rim.inner_radius = 0.262
		rim.outer_radius = 0.317
		rim.rings = 64
		rim.ring_segments = 8
		var rm := _mi(rim, m_carbon, w)
		rm.rotation_degrees = Vector3(0, 0, 90)
		rm.scale = Vector3(1.0, 0.55, 1.0)   # flatten the torus into a rim profile
		var spokes := SurfaceTool.new()
		spokes.begin(Mesh.PRIMITIVE_TRIANGLES)
		var spoke := CylinderMesh.new()
		spoke.top_radius = 0.0018
		spoke.bottom_radius = 0.0018
		spoke.height = 0.24
		spoke.radial_segments = 4
		spoke.rings = 1
		for k in 24:
			var ang := TAU * k / 24.0 + (0.06 if k % 2 == 0 else -0.06)
			var dir := Vector3(0, cos(ang), sin(ang))
			var side := 0.022 if k % 2 == 0 else -0.022
			var tmp := Node3D.new()
			orient(tmp, dir * 0.022 + Vector3(side, 0, 0), dir * 0.265)
			spokes.append_from(spoke, 0, tmp.transform)
			tmp.free()
		_mi(spokes.commit(), m_alu, w)
		var hub := CylinderMesh.new()
		hub.top_radius = 0.02
		hub.bottom_radius = 0.02
		hub.height = 0.1
		_mi(hub, m_alu, w).rotation_degrees = Vector3(0, 0, 90)
		_wheels.append(w)


func _build_frame(m_frame: Material, m_carbon: Material, m_alu: Material, m_rubber: Material) -> void:
	var st_top := SEAT_CLUSTER + Vector3(0, 0.05, 0.015)
	_tube(st_top, HEAD_TOP, 0.018, m_frame, self, 1.15)                    # top tube
	_tube(BB, HEAD_BOT, 0.024, m_frame, self, 1.45)                       # aero down tube
	_tube(BB, st_top, 0.019, m_frame, self, 1.4)                          # seat tube
	_tube(HEAD_TOP + Vector3(0, 0.02, 0.005), HEAD_BOT, 0.026, m_frame, self, 1.2, 0.022)  # tapered head tube
	_sphere(0.032, m_frame).position = BB
	for s: float in [-1.0, 1.0]:
		var drop := REAR + Vector3(s * 0.065, 0, 0)
		_tube(BB + Vector3(s * 0.035, 0, 0), drop, 0.012, m_frame, self, 1.3, 0.008)
		_tube(SEAT_CLUSTER + Vector3(s * 0.018, 0.0, 0.01), drop, 0.008, m_frame, self, 1.2, 0.006)
		_tube(HEAD_BOT + Vector3(s * 0.028, -0.02, 0), FRONT + Vector3(s * 0.05, 0, 0), 0.016, m_frame, self, 1.6, 0.009)
	_tube(SEAT_CLUSTER, Vector3(0, 0.905, 0.275), 0.0135, m_carbon, self, 1.3)   # seatpost
	# saddle: lofted, wide at the back, narrow nose
	var sad := MeshInstance3D.new()
	sad.mesh = loft([
		[0.0, 0.07, 0.022, 0, 0.0, Color(0.05, 0.05, 0.05)],
		[0.12, 0.068, 0.025, 0, 0.004, Color(0.05, 0.05, 0.05)],
		[0.18, 0.04, 0.02, 0, 0.004, Color(0.05, 0.05, 0.05)],
		[0.27, 0.017, 0.014, 0, 0.0, Color(0.05, 0.05, 0.05)],
	], 0.0, 14)
	var sad_mat := StandardMaterial3D.new()
	sad_mat.vertex_color_use_as_albedo = true
	sad_mat.roughness = 0.45
	sad_mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	sad.material_override = sad_mat
	add_child(sad)
	orient_lateral(sad, Vector3(0, 0.925, 0.42), Vector3(0, 0.928, 0.15))
	sad.position = Vector3(0, 0.928, 0.29)
	# integrated-ish stem and drop bars
	_tube(HEAD_TOP + Vector3(0, 0.02, 0), BAR, 0.017, m_carbon, self, 1.2)
	var bar_path: Array = []
	for k in 9:
		bar_path.append(BAR + Vector3(lerpf(-0.205, 0.205, k / 8.0), 0, 0))
	_mi(sweep(bar_path, 0.0135), m_carbon)
	for s: float in [-1.0, 1.0]:
		var p: Array = []
		var corner := BAR + Vector3(s * 0.205, 0, 0)
		# ramp forward to the hoods, then curve down and back into the drops
		p.append(corner)
		p.append(corner + Vector3(s * 0.004, 0.006, -0.035))
		p.append(Vector3(s * 0.21, HAND_Y - 0.01, HAND_Z + 0.02))
		for k in 7:
			var a := PI * 0.5 - PI * float(k) / 6.0
			p.append(Vector3(s * 0.212, 0.875 + sin(a) * 0.06, HAND_Z - 0.005 - cos(a) * 0.065))
		p.append(Vector3(s * 0.212, 0.815, -0.48))
		_mi(sweep(p, 0.0132), m_carbon)
		# brake hood + lever
		var hood := MeshInstance3D.new()
		hood.mesh = loft([
			[0.0, 0.018, 0.02, 0, 0, Color(0.04, 0.04, 0.04)],
			[0.04, 0.02, 0.024, 0, 0.004, Color(0.04, 0.04, 0.04)],
			[0.075, 0.016, 0.02, 0, 0.01, Color(0.04, 0.04, 0.04)],
			[0.09, 0.01, 0.012, 0, 0.012, Color(0.04, 0.04, 0.04)],
		], 0.0, 10)
		hood.material_override = sad_mat
		add_child(hood)
		orient_lateral(hood, Vector3(s * 0.21, HAND_Y - 0.02, HAND_Z + 0.04), Vector3(s * 0.21, HAND_Y + 0.0, HAND_Z - 0.05))
		hood.position = Vector3(s * 0.21, HAND_Y - 0.005, HAND_Z)
		_tube(Vector3(s * 0.212, HAND_Y - 0.02, HAND_Z - 0.04), Vector3(s * 0.212, 0.82, HAND_Z - 0.03), 0.006, m_alu)
	# bottle + cage
	var bottle := CylinderMesh.new()
	bottle.top_radius = 0.033
	bottle.bottom_radius = 0.036
	bottle.height = 0.2
	var bt := _mi(bottle, _mat(Color(0.93, 0.93, 0.9), 0.35))
	orient(bt, BB.lerp(HEAD_BOT, 0.25) + Vector3(0, 0.055, 0), BB.lerp(HEAD_BOT, 0.68) + Vector3(0, 0.055, 0))
	var _r := m_rubber


func _build_drivetrain(m_alu: Material, m_carbon: Material, m_chain: Material) -> void:
	var ring := CylinderMesh.new()
	ring.top_radius = 0.105
	ring.bottom_radius = 0.105
	ring.height = 0.005
	ring.radial_segments = 40
	var rg := _mi(ring, m_alu)
	rg.position = BB + Vector3(0.07, 0, 0)
	rg.rotation_degrees = Vector3(0, 0, 90)
	var spider := CylinderMesh.new()
	spider.top_radius = 0.07
	spider.bottom_radius = 0.07
	spider.height = 0.008
	spider.radial_segments = 5
	var sp := _mi(spider, m_carbon)
	sp.position = BB + Vector3(0.074, 0, 0)
	sp.rotation_degrees = Vector3(0, 0, 90)
	var cass := CylinderMesh.new()
	cass.top_radius = 0.03
	cass.bottom_radius = 0.055
	cass.height = 0.035
	cass.radial_segments = 24
	var cs := _mi(cass, m_alu)
	cs.position = REAR + Vector3(0.05, 0, 0)
	cs.rotation_degrees = Vector3(0, 0, -90)
	# chain runs (top and bottom) and a rear derailleur cage
	_chain.append(_tube(BB + Vector3(0.07, 0.105, 0), REAR + Vector3(0.055, 0.045, 0), 0.0045, m_chain))
	_chain.append(_tube(BB + Vector3(0.07, -0.105, 0), REAR + Vector3(0.055, -0.09, 0.02), 0.0045, m_chain))
	var der := BoxMesh.new()
	der.size = Vector3(0.012, 0.09, 0.03)
	var dm := _mi(der, m_carbon)
	dm.position = REAR + Vector3(0.06, -0.06, 0.015)
	dm.rotation_degrees = Vector3(-15, 0, 0)
	for s: float in [-1.0, 1.0]:
		var arm := BoxMesh.new()
		arm.size = Vector3(0.016, CRANK_L, 0.032)
		_cranks.append(_mi(arm, m_carbon))
		var pedal := BoxMesh.new()
		pedal.size = Vector3(0.085, 0.016, 0.075)
		_pedals.append(_mi(pedal, m_carbon))


func _build_rider(m_kit: Material, m_skin: Material, m_helmet: Material, m_glass: Material, m_shoe: Material, m_rubber: Material) -> void:
	var J := jersey
	var A := jersey_accent
	var S := shorts
	var SK := skin
	var front_zip := func(th: float) -> Color:
		return Color(0.15, 0.15, 0.16) if absf(wrapf(th, -PI, PI)) < 0.12 else (A if absf(absf(wrapf(th, -PI, PI)) - PI * 0.5) < 0.28 else J)
	var panels := func(th: float) -> Color:
		return A if absf(absf(wrapf(th, -PI, PI)) - PI * 0.5) < 0.28 else J
	var bib := func(th: float) -> Color:
		return S

	# Torso: pelvis -> neck base. +Z (front) is the chest/belly side.
	_torso = _mi(loft([
		[-0.06, 0.150, 0.125, 0, -0.012, S],
		[0.06, 0.160, 0.125, 0, -0.005, S],
		[0.17, 0.150, 0.110, 0, 0.0, S],
		[0.17, 0.150, 0.110, 0, 0.0, A],       # jersey hem (gripper band)
		[0.20, 0.148, 0.108, 0, 0.0, A],
		[0.20, 0.148, 0.108, 0, 0.0, panels],
		[0.32, 0.142, 0.100, 0, 0.002, front_zip],
		[0.48, 0.158, 0.112, 0, 0.010, front_zip],
		[0.56, 0.170, 0.118, 0, 0.014, A],
		[0.64, 0.176, 0.120, 0, 0.016, A],
		[0.64, 0.176, 0.120, 0, 0.016, front_zip],
		[0.80, 0.188, 0.112, 0, 0.010, front_zip],
		[0.92, 0.170, 0.095, 0, 0.000, panels],
		[1.00, 0.110, 0.075, 0, 0.000, J],
		[1.04, 0.062, 0.058, 0, 0.012, J],      # collar
	], TORSO_LEN * 1.1, 28), m_kit)
	_neck = _mi(loft([
		[0.0, 0.052, 0.05, 0, 0, SK], [1.0, 0.048, 0.046, 0, 0.005, SK],
	], 0.13, 14, false), m_skin)

	# Legs: thigh in bib shorts with a gripper hem above the knee, sculpted calf.
	for s: float in [-1.0, 1.0]:
		var thigh := _mi(loft([
			[0.00, 0.088, 0.092, 0, 0.0, S],
			[0.25, 0.084, 0.090, 0, 0.012, S],
			[0.55, 0.074, 0.080, 0, 0.012, S],
			[0.80, 0.064, 0.066, 0, 0.006, S],
			[0.80, 0.064, 0.066, 0, 0.006, A.darkened(0.2)],
			[0.86, 0.062, 0.062, 0, 0.004, A.darkened(0.2)],
			[0.86, 0.062, 0.062, 0, 0.004, SK],
			[1.00, 0.055, 0.058, 0, 0.0, SK],
		], THIGH, 20), m_kit)
		var knee := _sphere(0.054, m_skin)
		var shin := _mi(loft([
			[0.00, 0.050, 0.054, 0, 0.0, SK],
			[0.18, 0.056, 0.066, 0, -0.016, SK],     # calf bulge at the back (-Z)
			[0.40, 0.050, 0.058, 0, -0.012, SK],
			[0.70, 0.036, 0.040, 0, -0.002, SK],
			[0.80, 0.034, 0.037, 0, 0.0, Color(0.95, 0.95, 0.95)],   # sock
			[1.00, 0.031, 0.034, 0, 0.0, Color(0.95, 0.95, 0.95)],
		], SHIN, 18), m_kit)
		var white := shoe_color
		var sole := Color(0.07, 0.07, 0.07)
		var shoe_col := func(th: float) -> Color:
			return sole if cos(th) < -0.35 else white
		var shoe := _mi(loft([
			[0.00, 0.040, 0.045, 0, 0.005, shoe_col],
			[0.25, 0.046, 0.050, 0, 0.0, shoe_col],
			[0.65, 0.048, 0.038, 0, -0.006, shoe_col],
			[0.90, 0.038, 0.026, 0, -0.01, shoe_col],
			[1.00, 0.022, 0.016, 0, -0.01, shoe_col],
		], 0.27, 16), m_shoe)
		_legs.append({"side": s, "thigh": thigh, "knee": knee, "shin": shin, "shoe": shoe})

		var upper := _mi(loft([
			[0.00, 0.058, 0.058, 0, 0.0, J],
			[0.35, 0.050, 0.054, 0, 0.004, J],
			[0.55, 0.047, 0.050, 0, 0.004, J],
			[0.55, 0.047, 0.050, 0, 0.004, A],
			[0.62, 0.046, 0.049, 0, 0.004, A],
			[0.62, 0.045, 0.048, 0, 0.004, SK],
			[1.00, 0.037, 0.039, 0, 0.0, SK],
		], UPPER_ARM, 16), m_kit)
		var elbow := _sphere(0.037, m_skin)
		var fore := _mi(loft([
			[0.00, 0.038, 0.040, 0, 0.0, SK],
			[0.25, 0.044, 0.042, 0, 0.004, SK],
			[0.80, 0.030, 0.024, 0, 0.0, SK],
			[0.88, 0.029, 0.022, 0, 0.0, Color(0.06, 0.06, 0.06)],   # glove cuff
			[1.00, 0.030, 0.022, 0, 0.0, Color(0.06, 0.06, 0.06)],
		], FOREARM, 14), m_kit)
		var hand := MeshInstance3D.new()
		hand.mesh = loft([
			[0.0, 0.032, 0.022, 0, 0, Color(0.06, 0.06, 0.06)],
			[0.5, 0.040, 0.026, 0, 0.004, Color(0.06, 0.06, 0.06)],
			[1.0, 0.026, 0.02, 0, 0.0, Color(0.06, 0.06, 0.06)],
		], 0.09, 12)
		hand.material_override = m_shoe
		add_child(hand)
		var shoulder := _sphere(0.062, m_kit)
		(shoulder.mesh as SphereMesh).radial_segments = 16
		shoulder.material_override = _mat(J, 0.62)
		_arms.append({"side": s, "upper": upper, "elbow": elbow, "fore": fore, "hand": hand, "shoulder": shoulder})

	# Head: lofted skull and jaw (front is -Z here, the head node isn't oriented by orient()).
	_head = Node3D.new()
	add_child(_head)
	var head := MeshInstance3D.new()
	head.mesh = loft([
		[-0.115, 0.030, 0.030, 0, -0.065, SK],    # chin
		[-0.095, 0.052, 0.055, 0, -0.035, SK],
		[-0.060, 0.072, 0.082, 0, -0.012, SK],    # jaw
		[-0.020, 0.080, 0.096, 0, -0.004, SK],    # cheekbones
		[0.020, 0.082, 0.100, 0, 0.000, SK],      # brow
		[0.065, 0.078, 0.098, 0, 0.006, SK],
		[0.100, 0.060, 0.080, 0, 0.010, SK],
		[0.125, 0.025, 0.040, 0, 0.012, SK],
	], 0.0, 24)
	head.material_override = m_skin
	_head.add_child(head)
	var nose := _sphere(0.019, m_skin, _head)
	nose.position = Vector3(0, -0.018, -0.103)
	nose.scale = Vector3(0.8, 1.4, 1.0)
	for ex: float in [-1.0, 1.0]:
		var ear := _sphere(0.024, m_skin, _head)
		ear.position = Vector3(ex * 0.082, -0.005, 0.012)
		ear.scale = Vector3(0.45, 1.15, 0.8)
	# road helmet shell, longer at the back, with vent channels in the jersey colour
	var helmet := MeshInstance3D.new()
	helmet.mesh = loft([
		[0.000, 0.104, 0.140, 0, 0.022, helmet_color],
		[0.040, 0.112, 0.146, 0, 0.018, helmet_color],
		[0.085, 0.102, 0.132, 0, 0.012, helmet_color],
		[0.120, 0.078, 0.104, 0, 0.008, helmet_color],
		[0.145, 0.040, 0.062, 0, 0.004, helmet_color],
		[0.152, 0.008, 0.012, 0, 0.0, helmet_color],
	], 0.0, 28)
	helmet.material_override = m_helmet
	helmet.position = Vector3(0, 0.025, 0.0)
	_head.add_child(helmet)
	var vent := StandardMaterial3D.new()
	vent.albedo_color = Color(0.06, 0.06, 0.07)
	vent.roughness = 0.6
	for vx in [-0.055, -0.02, 0.02, 0.055]:
		var vm := BoxMesh.new()
		vm.size = Vector3(0.012, 0.012, 0.1)
		var v := _mi(vm, vent, _head)
		v.position = Vector3(vx, 0.16 - absf(vx) * 0.55, -0.02)
		v.rotation_degrees = Vector3(-8, 0, rad_to_deg(vx) * 10.0)
	for ex: float in [-1.0, 1.0]:
		_tube(Vector3(ex * 0.085, 0.02, 0.0), Vector3(ex * 0.055, -0.1, -0.03), 0.004, m_rubber, _head)
	# wraparound glasses: a curved band across the face
	var lens_path: Array = []
	for k in 9:
		var a := lerpf(-1.25, 1.25, k / 8.0)
		lens_path.append(Vector3(sin(a) * 0.088, 0.012, -cos(a) * 0.098 + 0.004))
	var lens := _mi(sweep(lens_path, 0.017, 8), m_glass, _head)
	lens.scale = Vector3(1, 1.15, 1)


func tick(dt: float) -> void:
	crank = fmod(crank + cadence / 60.0 * TAU * dt, TAU)
	for w in _wheels:
		w.rotation.x -= speed / WHEEL_R * dt
	_pose(dt)


func _pose(_dt: float) -> void:
	var sway := sin(crank) * 0.010
	var sc := SHOULDER_C + Vector3(sway, 0.004 * sin(crank * 2.0), 0)
	var pv := PELVIS + Vector3(sway * 0.5, 0.004 * sin(crank * 2.0 + 0.5), 0)
	# the loft spans -0.06..1.04 of TORSO_LEN*1.1 around its centre; anchor so 0 sits at the pelvis
	var spine := (sc - pv).normalized()
	var tl := TORSO_LEN * 1.1
	orient(_torso, pv - spine * (0.0 * tl), pv + spine * tl)
	_torso.position = pv + spine * tl * 0.5
	var head_c := sc + Vector3(0, 0.165, -0.125)
	orient(_neck, sc + Vector3(0, 0.03, 0.01), head_c + Vector3(0, -0.07, 0.03))
	_head.position = head_c
	_head.rotation_degrees = Vector3(6, sway * 60.0, 0)

	for i in 2:
		var leg = _legs[i]
		var s: float = leg["side"]
		var th := crank + (0.0 if s > 0 else PI)
		var pedal := BB + Vector3(s * 0.11, cos(th) * CRANK_L, -sin(th) * CRANK_L)
		var crank_node: MeshInstance3D = _cranks[i]
		orient(crank_node, BB + Vector3(s * 0.085, 0, 0), BB + Vector3(s * 0.085, cos(th) * CRANK_L, -sin(th) * CRANK_L))
		var pd: MeshInstance3D = _pedals[i]
		pd.position = pedal
		# ankle articulation: toes dip slightly through the bottom of the stroke
		var ankle_ang := 0.15 + 0.12 * sin(th + 0.6)
		var ankle := pedal + Vector3(0, 0.07, 0.04).rotated(Vector3.RIGHT, -ankle_ang * 0.3)
		var hip := HIP_C + Vector3(s * 0.092, 0, 0)
		var knee := ik(hip, ankle, THIGH, SHIN, Vector3(s * 0.1, 0.25, -1.0))
		orient(leg["thigh"], hip, knee)
		(leg["knee"] as Node3D).position = knee
		var shin_dir := (ankle - knee).normalized()
		orient(leg["shin"], knee, knee + shin_dir * SHIN)
		var heel := ankle + Vector3(0, -0.045, 0.07)
		var toe := pedal + Vector3(0, 0.02, -0.12).rotated(Vector3.RIGHT, ankle_ang * 0.4)
		orient_lateral(leg["shoe"], heel, toe)
		(leg["shoe"] as Node3D).position = (heel + toe) * 0.5

		var arm = _arms[i]
		var sh := sc + Vector3(s * 0.178, -0.025, 0.01)
		var hand := Vector3(s * 0.21, HAND_Y + 0.02, HAND_Z + 0.015)
		var elbow := ik(sh, hand, UPPER_ARM, FOREARM, Vector3(s * 0.5, -0.65, 0.5))
		(arm["shoulder"] as Node3D).position = sh
		orient(arm["upper"], sh, elbow)
		(arm["elbow"] as Node3D).position = elbow
		orient(arm["fore"], elbow, hand)
		orient_lateral(arm["hand"], hand + Vector3(0, 0.01, 0.03), hand + Vector3(0, -0.01, -0.06))
		(arm["hand"] as Node3D).position = hand + Vector3(0, 0.0, -0.015)
