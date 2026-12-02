extends Node3D
## Open Ride - Godot client prototype.
## Builds the world from data/ (see tools/build_world.py): heightmap terrain, sea, the
## Seafoam Circuit road from a real recorded ride (asphalt on land, timber boardwalk over
## water), trees/rocks/grass, and a group of procedurally modelled riders.
##
## Controls: W/S change speed, C cycle camera, right-drag orbit (chase cam), wheel zoom.
## Screenshot mode: run with `-- --shots=<dir>` to capture a fixed set of views and quit.

const Cyclist = preload("res://scripts/cyclist.gd")

const ROAD_W := 7.0
const DECK_W := 7.6
const ROAD_LIFT := 0.06
const PLAYER_LANE := 1.4

var world_dir := "res://data/"   # --world=<name> loads res://worlds/<name>/
const TestTrainer = preload("res://scripts/test_trainer.gd")
const FitWriter = preload("res://scripts/fit_writer.gd")
const HostTrainer = preload("res://scripts/host_trainer.gd")
const FALLBACK_LATLON := Vector2(-11.64, 166.95)   # worlds with no real place: a spot in the Pacific

## The host Android app (Oath Strong) when we run inside it, else null.
var host_app: Object = Engine.get_singleton("OathStrong") if Engine.has_singleton("OathStrong") else null
var geo_origin := FALLBACK_LATLON
var trainer = TestTrainer.new()   # replaced by HostTrainer inside Oath Strong
var is_mobile := false
var ground_texture: Texture2D
var world_ready := false
var loading_layer: CanvasLayer
var trainer_panel: Panel
var trainer_btn_label: Label
var trainer_status: Label
var hud_cadence: Label
const RIDER_MASS := 83.0
var osm_data: Dictionary = {}     # non-empty for OpenStreetMap-built worlds
var pts := PackedVector3Array()
var bridge := PackedByteArray()
var rights := PackedVector3Array()
var n_pts := 0
var lap_len := 0.0

var heights := PackedFloat32Array()
var tx0 := 0.0
var tz0 := 0.0
var tcell := 4.0
var tnx := 0
var tnz := 0

var riders: Array = []   # {node: Cyclist, offset: float, lane: float, color: Color, lean: float}
var player_dist := 0.0
var player_speed := 9.4     # m/s
var target_speed := 9.4
var elapsed := 0.0

var cam: Camera3D
var cam_mode := 0
const CAM_MODES := ["chase", "side", "front", "high", "water"]
var cam_yaw := 0.0
var cam_pitch := 0.0
var cam_dist := 2.7
var cam_snap := true
var cam_off := Vector3.ZERO
var orbiting := false

var hud_speed: Label
var hud_power: Label
var hud_dist: Label
var hud_time: Label
var hud_grade: Label
var minimap: Control
var shots_dir := ""
var rng := RandomNumberGenerator.new()

# Live mode (zoffline via bridge/live_bridge.py over localhost UDP).
var live_port := 47001      # --live-port=N   (riders from the bridge)
const LIVE_TIMEOUT_S := 6.0
const LIVE_COLORS := [
	Color(0.80, 0.08, 0.10), Color(0.20, 0.55, 0.95), Color(0.70, 0.05, 0.25), Color(0.10, 0.55, 0.30),
	Color(0.25, 0.25, 0.28), Color(0.95, 0.80, 0.10), Color(0.55, 0.20, 0.75), Color(0.05, 0.65, 0.70),
	Color(0.95, 0.55, 0.65), Color(0.45, 0.30, 0.15), Color(0.60, 0.85, 0.20), Color(0.15, 0.25, 0.60),
]
var live_mode := false
var follow_name := ""          # --follow=<name>: spectate that live rider instead of riding
var follow_r: Dictionary = {}
var live_origin := Vector2.ZERO
var live_udp := PacketPeerUDP.new()
var live_out := PacketPeerUDP.new()   # our position -> player_bridge.py
var live_out_port := 47002  # --out-port=N    (our position to the bridge)
var start_dist := -1.0      # --start=metres along the route
var live_send_t := 0.0
var bridge_mode := false   # started with --live/--follow: positions go to a local Python bridge
var live_log_t := 0.0
var my_name := "You"   # replaced by the account name the bridge rides as
var imperial := true    # miles/mph/feet by default; --metric for km/kmh/m

# Direct zoffline connection (no bridge) - see scripts/zo/.
const ZwiftRoute = preload("res://scripts/zo/zwift_route.gd")
const OWN_COURSE := 250            # course id for our own worlds (Zwift's are all small numbers)
var settings_path := "user://server.cfg"   # --settings=<name> uses user://<name>.cfg (testing)
var zo: Node
var zroute = null                  # real Zwift road data for this world (null for our own worlds)
var settings := ConfigFile.new()
var server_panel: Panel
var server_fields := {}
var server_status: Label
var world_select: OptionButton
var rideon_btn: Button
var zo_send_t := 0.0
var ridden_m := 0.0
# ride recording (for End ride -> FIT file / zoffline activity)
var rec_samples: Array = []
var rec_start_unix := 0.0
var rec_next := 0.0
var rec_moving_s := 0.0
var rec_energy := 0.0       # J
var rec_cad_sum := 0.0
var rec_max_power := 0.0
var rec_max_speed := 0.0
var rec_ascent := 0.0
var rec_last_alt := NAN
var end_panel: Panel
var end_stats: Label
var end_status: Label
var end_buttons: Array = []
var end_snapshot := {}
var end_test_at := -1.0
var lap_start_t := -1.0
var lap_energy := 0.0
var prev_lap_dist := -1.0
signal start_chosen(mode: String)
var start_online := false   # chose "Connect & ride" on the start screen
var fps_label: Label
var rideons_received := 0
var rideon_toast: Label
var rideon_toast_t := 0.0
var rideon_test_at := -1.0   # --rideon-after=N: give one automatically (testing)
var live_by_id := {}
var live_last_packet := -100.0
var roster_text: RichTextLabel
var roster_panel: Panel
var live_status: Label


# --------------------------------------------------------------------------------- data ---

func _load_data() -> void:
	var route = JSON.parse_string(FileAccess.get_file_as_string(world_dir + "route.json"))
	lap_len = route["lap_length"]
	geo_origin = FALLBACK_LATLON
	if route.has("origin_latlon"):
		geo_origin = Vector2(route["origin_latlon"][0], route["origin_latlon"][1])
	if route.has("origin_m"):
		live_origin = Vector2(route["origin_m"][0], route["origin_m"][1])
	for p in route["points"]:
		pts.append(Vector3(p[0], p[1], p[2]))
	for b in route["bridge"]:
		bridge.append(int(b))
	n_pts = pts.size()
	rights.resize(n_pts)
	for i in n_pts:
		var t := pts[(i + 3) % n_pts] - pts[(i - 3 + n_pts) % n_pts]
		t.y = 0.0
		rights[i] = t.normalized().cross(Vector3.UP).normalized()

	var meta = JSON.parse_string(FileAccess.get_file_as_string(world_dir + "terrain.json"))
	tx0 = meta["x0"]
	tz0 = meta["z0"]
	tcell = meta["cell"]
	tnx = int(meta["nx"])
	tnz = int(meta["nz"])
	heights = FileAccess.get_file_as_bytes(world_dir + "terrain.f32").to_float32_array()


func h_at(x: float, z: float) -> float:
	var fx := (x - tx0) / tcell
	var fz := (z - tz0) / tcell
	var i := clampi(int(floor(fx)), 0, tnx - 2)
	var j := clampi(int(floor(fz)), 0, tnz - 2)
	var u := clampf(fx - i, 0.0, 1.0)
	var v := clampf(fz - j, 0.0, 1.0)
	var a := heights[j * tnx + i]
	var b := heights[j * tnx + i + 1]
	var c := heights[(j + 1) * tnx + i]
	var d := heights[(j + 1) * tnx + i + 1]
	return lerpf(lerpf(a, b, u), lerpf(c, d, u), v)


func route_at(d: float) -> Vector3:
	d = fposmod(d, lap_len)
	var i := int(floor(d)) % n_pts
	return pts[i].lerp(pts[(i + 1) % n_pts], d - floor(d))


func right_at(d: float) -> Vector3:
	var i := int(floor(fposmod(d, lap_len))) % n_pts
	return rights[i].lerp(rights[(i + 1) % n_pts], fposmod(d, 1.0)).normalized()


func heading_at(d: float) -> Vector3:
	var t := route_at(d + 2.5) - route_at(d - 2.5)
	t.y = 0.0
	return t.normalized()


func grade_at(d: float) -> float:
	var a := route_at(d - 5.0)
	var b := route_at(d + 5.0)
	var run := Vector2(b.x - a.x, b.z - a.z).length()
	return (b.y - a.y) / maxf(run, 0.1)


func curvature_right_at(d: float) -> float:
	var t1 := heading_at(d - 6.0)
	var t2 := heading_at(d + 6.0)
	return -asin(clampf(t1.cross(t2).y, -1.0, 1.0)) / 12.0


# ---------------------------------------------------------------------------- world -------

func _ready() -> void:
	if host_app != null:
		trainer = HostTrainer.new(host_app)
		get_tree().quit_on_go_back = false   # the back button opens End ride instead
	rng.seed = 42
	# --as-mobile: exercise the phone code path on a desktop (for testing without a device)
	is_mobile = OS.has_feature("mobile") or OS.get_name() in ["Android", "iOS"] \
			or "--as-mobile" in OS.get_cmdline_user_args()
	# Eafoamsay Ircuitcay (res://data/) rides a real Zwift route so riders on the real Zwift
	# client can see us; fall back to Central Park if it's missing.
	if not FileAccess.file_exists("res://data/route.json"):
		world_dir = "res://worlds/central_park/"
	if is_mobile:
		DisplayServer.screen_set_keep_on(true)
		Engine.max_fps = 30   # steady 30 beats a 60 that thermal-throttles mid-workout
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--settings="):
			settings_path = "user://%s.cfg" % a.substr(11)
	settings.load(settings_path)
	cam_mode = clampi(int(settings.get_value("prefs", "camera", 0)), 0, CAM_MODES.size() - 1)
	match str(settings.get_value("server", "world", "")):
		"central_park":
			world_dir = "res://worlds/central_park/"
		"eafoamsay":
			if FileAccess.file_exists("res://data/route.json"):
				world_dir = "res://data/"
	zo = load("res://scripts/zo/zoffline_client.gd").new()
	add_child(zo)
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--shots="):
			shots_dir = a.substr(8)
		elif a == "--live":
			live_mode = true
			bridge_mode = true
		elif a.begins_with("--live-port="):
			live_port = int(a.substr(12))
		elif a.begins_with("--out-port="):
			live_out_port = int(a.substr(11))
		elif a == "--metric":
			imperial = false
		elif a.begins_with("--rideon-after="):
			rideon_test_at = float(a.substr(15))
		elif a.begins_with("--cam="):
			cam_mode = int(a.substr(6))
		elif a.begins_with("--start="):
			start_dist = float(a.substr(8))
		elif a.begins_with("--world="):
			world_dir = "res://worlds/%s/" % a.substr(8)
		elif a.begins_with("--end-save-after="):
			end_test_at = float(a.substr(17))
		elif a.begins_with("--follow="):
			follow_name = a.substr(9).to_lower()
			live_mode = true
	var world_arg := false
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--world="):
			world_arg = true
	var dev_launch: bool = shots_dir != "" or bridge_mode or follow_name != "" or world_arg \
			or bool(settings.get_value("server", "autoconnect", false))
	if not dev_launch:
		start_online = (await _start_menu()) == "online"
	_show_loading()
	# let the loading screen draw before the (multi-second, on a phone) world build
	await get_tree().process_frame
	await get_tree().process_frame
	var t0 := Time.get_ticks_msec()
	_load_data()
	if FileAccess.file_exists(world_dir + "osm_world.json"):
		osm_data = JSON.parse_string(FileAccess.get_file_as_string(world_dir + "osm_world.json"))
	_build_environment()
	_build_terrain()
	if osm_data.is_empty():
		_build_water()
		_build_road()
		_build_bridges()
	else:
		var ow = load("res://scripts/osm_world.gd").new()
		ow.data = osm_data
		ow.main = self
		add_child(ow)
		ow.build()
	_build_arch()
	_build_scatter()
	if osm_data.is_empty():
		_build_grass()
	_spawn_riders()
	_build_camera()
	_build_hud()
	print("world built in %d ms" % (Time.get_ticks_msec() - t0))
	if "--stats" in OS.get_cmdline_user_args():
		var counts := {}
		var stack: Array[Node] = [self]
		while not stack.is_empty():
			var n: Node = stack.pop_back()
			var key := n.get_class()
			if n is MultiMeshInstance3D:
				key += " (%d instances, range %d)" % [(n as MultiMeshInstance3D).multimesh.instance_count, int((n as GeometryInstance3D).visibility_range_end)]
			counts[key] = counts.get(key, 0) + 1
			stack.append_array(n.get_children())
		var keys := counts.keys()
		keys.sort_custom(func(a, b): return counts[a] > counts[b])
		for k in keys.slice(0, 12):
			print("nodes: %5d  %s" % [counts[k], k])
	loading_layer.queue_free()
	world_ready = true
	zroute = ZwiftRoute.load_from(world_dir + "zwift_route.json")
	zo.status.connect(func(t: String):
		server_status.text = t
		_show_toast(t)
		print("zoffline: ", t))
	if bool(settings.get_value("prefs", "test_trainer", false)) and not trainer.connected:
		_toggle_trainer()   # it was on last time
	if settings.get_value("server", "autoconnect", false):   # test hook
		settings.set_value("server", "autoconnect", false)
		settings.save(settings_path)
		_connect_from_settings()
	elif start_online:
		_connect_from_settings()
	if "--trainer" in OS.get_cmdline_user_args():
		_toggle_trainer()
		trainer_panel.visible = true
	if live_mode:
		live_out.set_dest_address("127.0.0.1", live_out_port)
		var err := live_udp.bind(live_port, "127.0.0.1")
		print("live mode: listening on udp %d, sending to %d (%s)" % [live_port, live_out_port, error_string(err)])
	if shots_dir != "":
		_run_shots()


func _build_environment() -> void:
	var env := Environment.new()
	env.background_mode = Environment.BG_SKY
	var sky := Sky.new()
	var sky_mat := ShaderMaterial.new()
	sky_mat.shader = load("res://shaders/sky.gdshader")
	sky_mat.set_shader_parameter("cheap", is_mobile)
	sky.sky_material = sky_mat
	sky.radiance_size = Sky.RADIANCE_SIZE_256
	env.sky = sky
	env.ambient_light_source = Environment.AMBIENT_SOURCE_SKY
	env.ambient_light_energy = 1.0
	env.reflected_light_source = Environment.REFLECTION_SOURCE_SKY
	env.tonemap_mode = Environment.TONE_MAPPER_ACES
	env.tonemap_exposure = 1.0
	env.tonemap_white = 6.0
	var forward_plus := RenderingServer.get_current_rendering_method() == "forward_plus"
	env.ssao_enabled = forward_plus
	env.ssao_radius = 1.5
	env.ssao_intensity = 1.8
	env.ssil_enabled = forward_plus
	env.glow_enabled = true
	env.glow_intensity = 0.35
	env.glow_bloom = 0.02
	env.glow_hdr_threshold = 1.3
	env.fog_enabled = true
	env.fog_light_color = Color(0.70, 0.80, 0.92)
	env.fog_density = 0.00045
	env.fog_aerial_perspective = 0.55
	env.fog_sky_affect = 0.0
	env.adjustment_enabled = true
	env.adjustment_saturation = 1.08
	env.adjustment_contrast = 1.04
	var we := WorldEnvironment.new()
	we.environment = env
	add_child(we)

	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-36, 38, 0)
	sun.light_energy = 1.35
	sun.light_color = Color(1.0, 0.95, 0.86)
	sun.shadow_enabled = not "--no-shadows" in OS.get_cmdline_user_args()
	sun.directional_shadow_mode = DirectionalLight3D.SHADOW_PARALLEL_4_SPLITS
	sun.directional_shadow_max_distance = 80.0 if is_mobile else 260.0
	if is_mobile:
		sun.directional_shadow_mode = DirectionalLight3D.SHADOW_PARALLEL_2_SPLITS
	sun.shadow_blur = 1.2
	add_child(sun)


func _build_terrain() -> void:
	var verts := PackedVector3Array()
	var normals := PackedVector3Array()
	verts.resize(tnx * tnz)
	normals.resize(tnx * tnz)
	for j in tnz:
		var jm := maxi(j - 1, 0)
		var jp := mini(j + 1, tnz - 1)
		for i in tnx:
			var k := j * tnx + i
			var h := heights[k]
			verts[k] = Vector3(tx0 + i * tcell, h, tz0 + j * tcell)
			var hl := heights[j * tnx + maxi(i - 1, 0)]
			var hr := heights[j * tnx + mini(i + 1, tnx - 1)]
			var hd := heights[jm * tnx + i]
			var hu := heights[jp * tnx + i]
			normals[k] = Vector3(hl - hr, 2.0 * tcell, hd - hu).normalized()
	var idx := PackedInt32Array()
	idx.resize((tnx - 1) * (tnz - 1) * 6)
	var w := 0
	for j in tnz - 1:
		for i in tnx - 1:
			var a := j * tnx + i
			var b := a + 1
			var c := a + tnx
			var d := c + 1
			idx[w] = a; idx[w + 1] = b; idx[w + 2] = c
			idx[w + 3] = b; idx[w + 4] = d; idx[w + 5] = c
			w += 6
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_NORMAL] = normals
	arrays[Mesh.ARRAY_INDEX] = idx
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	var mat := ShaderMaterial.new()
	mat.shader = load("res://shaders/terrain.gdshader")
	mat.set_shader_parameter("cheap", is_mobile)
	if not osm_data.is_empty():
		var g: Dictionary = osm_data["ground"]
		# PNG bytes under a neutral extension so the exporter ships them as-is
		var img := Image.new()
		img.load_png_from_buffer(FileAccess.get_file_as_bytes(world_dir + str(g["file"])))
		mat.set_shader_parameter("use_ground_tex", true)
		ground_texture = ImageTexture.create_from_image(img)
		mat.set_shader_parameter("ground_tex", ground_texture)
		mat.set_shader_parameter("ground_rect", Vector4(g["x0"], g["z0"], g["w"], g["h"]))
		mat.set_shader_parameter("outside_color", Vector3(0.44, 0.38, 0.25))
	var mi := MeshInstance3D.new()
	mi.mesh = mesh
	mi.material_override = mat
	if is_mobile:
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF   # huge mesh; receives only
	add_child(mi)


func _build_water() -> void:
	var plane := PlaneMesh.new()
	plane.size = Vector2(9000, 9000)
	var mat := ShaderMaterial.new()
	mat.shader = load("res://shaders/water_mobile.gdshader" if is_mobile else "res://shaders/water.gdshader")
	var mi := MeshInstance3D.new()
	mi.mesh = plane
	mi.material_override = mat
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(mi)


func _quad(st: SurfaceTool, a: Vector3, b: Vector3, c: Vector3, d: Vector3,
		ua: Vector2, ub: Vector2, uc: Vector2, ud: Vector2, n: Vector3) -> void:
	# a-b-c-d around the quad
	# Godot treats clockwise (as seen from the normal's side) as the front face.
	var flip := (b - a).cross(c - a).dot(n) > 0.0
	st.set_normal(n)
	st.set_uv(ua); st.add_vertex(a)
	if flip:
		st.set_uv(uc); st.add_vertex(c)
		st.set_uv(ub); st.add_vertex(b)
	else:
		st.set_uv(ub); st.add_vertex(b)
		st.set_uv(uc); st.add_vertex(c)
	st.set_uv(ua); st.add_vertex(a)
	if flip:
		st.set_uv(ud); st.add_vertex(d)
		st.set_uv(uc); st.add_vertex(c)
	else:
		st.set_uv(uc); st.add_vertex(c)
		st.set_uv(ud); st.add_vertex(d)


func _build_road() -> void:
	var asphalt := SurfaceTool.new()
	asphalt.begin(Mesh.PRIMITIVE_TRIANGLES)
	var deck := SurfaceTool.new()
	deck.begin(Mesh.PRIMITIVE_TRIANGLES)
	var verge := SurfaceTool.new()
	verge.begin(Mesh.PRIMITIVE_TRIANGLES)
	var v := 0.0
	for i in n_pts:
		var j := (i + 1) % n_pts
		var p0 := pts[i] + Vector3(0, ROAD_LIFT, 0)
		var p1 := pts[j] + Vector3(0, ROAD_LIFT, 0)
		var r0 := rights[i]
		var r1 := rights[j]
		var seg := Vector2(p1.x - p0.x, p1.z - p0.z).length()
		var v1 := v + seg
		var on_bridge := bridge[i] == 1 or bridge[j] == 1
		var hw := (DECK_W if on_bridge else ROAD_W) * 0.5
		var st := deck if on_bridge else asphalt
		_quad(st, p0 - r0 * hw, p0 + r0 * hw, p1 + r1 * hw, p1 - r1 * hw,
				Vector2(0, v), Vector2(1, v), Vector2(1, v1), Vector2(0, v1), Vector3.UP)
		if not on_bridge:
			for s: float in [-1.0, 1.0]:
				var e0 := p0 + r0 * hw * s
				var e1 := p1 + r1 * hw * s
				var o0 := p0 + r0 * (hw + 1.1) * s + Vector3(0, -0.3, 0)
				var o1 := p1 + r1 * (hw + 1.1) * s + Vector3(0, -0.3, 0)
				_quad(verge, e0, o0, o1, e1, Vector2(0, v), Vector2(1, v), Vector2(1, v1), Vector2(0, v1), Vector3.UP)
		v = v1
	var road_mat := ShaderMaterial.new()
	road_mat.shader = load("res://shaders/road.gdshader")
	road_mat.set_shader_parameter("cheap", is_mobile)
	road_mat.set_shader_parameter("surface_kind", 0)
	var deck_mat := ShaderMaterial.new()
	deck_mat.shader = road_mat.shader
	deck_mat.set_shader_parameter("cheap", is_mobile)
	deck_mat.set_shader_parameter("surface_kind", 1)
	var verge_mat := StandardMaterial3D.new()
	verge_mat.albedo_color = Color(0.36, 0.35, 0.28)
	verge_mat.roughness = 1.0
	for pair in [[asphalt, road_mat], [deck, deck_mat], [verge, verge_mat]]:
		var mi := MeshInstance3D.new()
		mi.mesh = pair[0].commit()
		mi.material_override = pair[1]
		add_child(mi)


func _build_bridges() -> void:
	var wood := StandardMaterial3D.new()
	wood.albedo_color = Color(0.38, 0.28, 0.19)
	wood.roughness = 0.85
	var pile_mat := StandardMaterial3D.new()
	pile_mat.albedo_color = Color(0.30, 0.25, 0.20)
	pile_mat.roughness = 0.9
	var rails := SurfaceTool.new()
	rails.begin(Mesh.PRIMITIVE_TRIANGLES)
	var post_xf: Array[Transform3D] = []
	var pile_xf: Array[Transform3D] = []
	var lamp_xf: Array[Transform3D] = []
	var hw := DECK_W * 0.5
	var since_post := 0.0
	var since_pile := 0.0
	var since_lamp := 20.0
	for i in n_pts:
		var j := (i + 1) % n_pts
		if bridge[i] == 0 or bridge[j] == 0:
			continue
		var p0 := pts[i] + Vector3(0, ROAD_LIFT, 0)
		var p1 := pts[j] + Vector3(0, ROAD_LIFT, 0)
		var r0 := rights[i]
		var r1 := rights[j]
		for s: float in [-1.0, 1.0]:
			# Deck fascia (thickness) and two rails per side.
			var a := p0 + r0 * hw * s
			var b := p1 + r1 * hw * s
			_quad(rails, a, b, b + Vector3(0, -0.55, 0), a + Vector3(0, -0.55, 0),
					Vector2.ZERO, Vector2.ZERO, Vector2.ZERO, Vector2.ZERO, r0 * s)
			for rh: float in [1.05, 0.55]:
				var ia := p0 + r0 * (hw - 0.12) * s + Vector3(0, rh, 0)
				var ib := p1 + r1 * (hw - 0.12) * s + Vector3(0, rh, 0)
				var th := 0.09
				_quad(rails, ia, ib, ib + r1 * 0.08 * s, ia + r0 * 0.08 * s,
						Vector2.ZERO, Vector2.ZERO, Vector2.ZERO, Vector2.ZERO, Vector3.UP)
				_quad(rails, ia, ib, ib + Vector3(0, -th, 0), ia + Vector3(0, -th, 0),
						Vector2.ZERO, Vector2.ZERO, Vector2.ZERO, Vector2.ZERO, -r0 * s)
				var oa := ia + r0 * 0.08 * s
				var ob := ib + r1 * 0.08 * s
				_quad(rails, oa, ob, ob + Vector3(0, -th, 0), oa + Vector3(0, -th, 0),
						Vector2.ZERO, Vector2.ZERO, Vector2.ZERO, Vector2.ZERO, r0 * s)
		# underside
		_quad(rails, p0 - r0 * hw + Vector3(0, -0.55, 0), p0 + r0 * hw + Vector3(0, -0.55, 0),
				p1 + r1 * hw + Vector3(0, -0.55, 0), p1 - r1 * hw + Vector3(0, -0.55, 0),
				Vector2.ZERO, Vector2.ZERO, Vector2.ZERO, Vector2.ZERO, Vector3.DOWN)
		since_post += 1.0
		since_pile += 1.0
		since_lamp += 1.0
		var fwd := (p1 - p0).normalized()
		var basis := Basis(r0, Vector3.UP, -Vector3(fwd.x, 0, fwd.z).normalized())
		if since_post >= 2.4:
			since_post = 0.0
			for s: float in [-1.0, 1.0]:
				post_xf.append(Transform3D(basis, p0 + r0 * (hw - 0.08) * s + Vector3(0, 0.55, 0)))
		if since_pile >= 9.0:
			since_pile = 0.0
			for s: float in [-1.0, 1.0]:
				var top := p0 + r0 * (hw - 0.4) * s + Vector3(0, -0.5, 0)
				if _on_other_road(top, i):
					continue
				var bottom := minf(h_at(top.x, top.z), -1.0) - 1.0
				if h_at(top.x, top.z) > 0.0:
					bottom = h_at(top.x, top.z) - 0.3
				var len := top.y - bottom
				pile_xf.append(Transform3D(Basis().scaled(Vector3(1, len, 1)), Vector3(top.x, (top.y + bottom) * 0.5, top.z)))
		if since_lamp >= 30.0:
			since_lamp = 0.0
			lamp_xf.append(Transform3D(basis, p0 + r0 * (hw - 0.05)))
	var mi := MeshInstance3D.new()
	mi.mesh = rails.commit()
	mi.material_override = wood
	add_child(mi)

	var post := BoxMesh.new()
	post.size = Vector3(0.13, 1.1, 0.13)
	_multimesh(post, wood, post_xf)
	var pile := CylinderMesh.new()
	pile.top_radius = 0.24
	pile.bottom_radius = 0.28
	pile.height = 1.0
	pile.radial_segments = 10
	_multimesh(pile, pile_mat, pile_xf)

	# Lamp posts along the boardwalk.
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var pole := CylinderMesh.new()
	pole.top_radius = 0.05
	pole.bottom_radius = 0.07
	pole.height = 4.2
	st.append_from(pole, 0, Transform3D(Basis(), Vector3(0, 2.1, 0)))
	var arm := CylinderMesh.new()
	arm.top_radius = 0.035
	arm.bottom_radius = 0.035
	arm.height = 0.8
	st.append_from(arm, 0, Transform3D(Basis(Vector3(0, 0, 1), PI / 2), Vector3(-0.4, 4.15, 0)))
	var lamp_mesh := st.commit()
	var shade := SphereMesh.new()
	shade.radius = 0.2
	shade.height = 0.22
	shade.is_hemisphere = true
	var st2 := SurfaceTool.new()
	st2.begin(Mesh.PRIMITIVE_TRIANGLES)
	st2.append_from(shade, 0, Transform3D(Basis(), Vector3(-0.78, 4.0, 0)))
	st2.commit(lamp_mesh)
	var metal := StandardMaterial3D.new()
	metal.albedo_color = Color(0.18, 0.2, 0.22)
	metal.metallic = 0.7
	metal.roughness = 0.4
	lamp_mesh.surface_set_material(0, metal)
	lamp_mesh.surface_set_material(1, metal)
	_multimesh(lamp_mesh, null, lamp_xf)


## True if p sits over a different (lower) part of the route, e.g. the road under an overpass.
func _on_other_road(p: Vector3, own_index: int) -> bool:
	for k in range(0, n_pts, 2):
		var along := absi(k - own_index)
		if mini(along, n_pts - along) < 60:
			continue
		var q := pts[k]
		if Vector2(q.x - p.x, q.z - p.z).length() < ROAD_W * 0.5 + 2.0 and q.y < p.y - 2.0:
			return true
	return false


func _multimesh(mesh: Mesh, mat: Material, xfs: Array, customs: Array = []) -> MultiMeshInstance3D:
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_custom_data = customs.size() > 0
	mm.mesh = mesh
	mm.instance_count = xfs.size()
	for k in xfs.size():
		mm.set_instance_transform(k, xfs[k])
		if customs.size() > 0:
			mm.set_instance_custom_data(k, customs[k])
	var mmi := MultiMeshInstance3D.new()
	mmi.multimesh = mm
	if mat != null:
		mmi.material_override = mat
	add_child(mmi)
	return mmi


func _build_arch() -> void:
	var p := pts[0] + Vector3(0, ROAD_LIFT, 0)
	var f := heading_at(0.0)
	var r := rights[0]
	var root := Node3D.new()
	root.transform = Transform3D(Basis(r, Vector3.UP, -f), p)
	add_child(root)
	var orange := StandardMaterial3D.new()
	orange.albedo_color = Color(0.98, 0.42, 0.08)
	orange.roughness = 0.45
	var teal := StandardMaterial3D.new()
	teal.albedo_color = Color(0.05, 0.55, 0.75)
	teal.roughness = 0.4
	var radius := DECK_W * 0.5 + 0.7
	var base_h := 2.3
	var segs := 28
	for k in segs:
		var a0 := PI * k / segs
		var a1 := PI * (k + 1) / segs
		for layer in [[radius, 0.62, 0.9, orange], [radius - 0.38, 0.14, 0.95, teal]]:
			var rr: float = layer[0]
			var q0 := Vector3(cos(a0) * rr, base_h + sin(a0) * rr, 0)
			var q1 := Vector3(cos(a1) * rr, base_h + sin(a1) * rr, 0)
			var box := BoxMesh.new()
			box.size = Vector3(layer[1], q0.distance_to(q1) + 0.05, layer[2])
			var mi := MeshInstance3D.new()
			mi.mesh = box
			mi.material_override = layer[3]
			root.add_child(mi)
			Cyclist.orient(mi, q0, q1)
	for s: float in [-1.0, 1.0]:
		var leg := BoxMesh.new()
		leg.size = Vector3(0.62, base_h, 0.9)
		var mi := MeshInstance3D.new()
		mi.mesh = leg
		mi.material_override = orange
		mi.position = Vector3(s * radius, base_h * 0.5, 0)
		root.add_child(mi)
		var foot := BoxMesh.new()
		foot.size = Vector3(0.9, 0.3, 1.3)
		var fm := MeshInstance3D.new()
		fm.mesh = foot
		fm.material_override = teal
		fm.position = Vector3(s * radius, 0.15, 0)
		root.add_child(fm)
	var banner := BoxMesh.new()
	banner.size = Vector3(4.2, 0.8, 0.12)
	var bm := MeshInstance3D.new()
	bm.mesh = banner
	var dark := StandardMaterial3D.new()
	dark.albedo_color = Color(0.06, 0.07, 0.09)
	bm.material_override = dark
	bm.position = Vector3(0, base_h + radius - 0.95, 0)
	root.add_child(bm)
	for side: float in [-1.0, 1.0]:
		var lbl := Label3D.new()
		lbl.text = "START  ·  FINISH"
		lbl.font_size = 84
		lbl.pixel_size = 0.0055
		lbl.outline_size = 0
		lbl.modulate = Color(1, 1, 1)
		lbl.position = Vector3(0, base_h + radius - 0.95, side * 0.07)
		lbl.rotation_degrees = Vector3(0, 0 if side > 0 else 180, 0)
		root.add_child(lbl)


func _tree_mesh(kind: int) -> ArrayMesh:
	var trunk := SurfaceTool.new()
	trunk.begin(Mesh.PRIMITIVE_TRIANGLES)
	var crown := SurfaceTool.new()
	crown.begin(Mesh.PRIMITIVE_TRIANGLES)
	var trunk_col := Color(0.30, 0.22, 0.15)
	var crown_col := Color(0.18, 0.34, 0.10)
	match kind:
		0: # pine
			var c := CylinderMesh.new()
			c.top_radius = 0.1; c.bottom_radius = 0.22; c.height = 3.0; c.radial_segments = 7
			trunk.append_from(c, 0, Transform3D(Basis(), Vector3(0, 1.5, 0)))
			var tiers := [[2.5, 3.0, 2.6], [2.05, 2.7, 4.1], [1.55, 2.4, 5.5], [0.95, 2.0, 6.8]]
			for t in tiers:
				var cone := CylinderMesh.new()
				cone.top_radius = 0.0; cone.bottom_radius = t[0]; cone.height = t[1]
				cone.radial_segments = 6 if is_mobile else 9; cone.rings = 1
				crown.append_from(cone, 0, Transform3D(Basis(), Vector3(0, t[2], 0)))
			crown_col = Color(0.10, 0.24, 0.11)
		1: # broadleaf
			var c := CylinderMesh.new()
			c.top_radius = 0.16; c.bottom_radius = 0.3; c.height = 3.6; c.radial_segments = 7
			trunk.append_from(c, 0, Transform3D(Basis(), Vector3(0, 1.8, 0)))
			var blobs := [[2.3, Vector3(0, 4.7, 0)], [1.7, Vector3(1.3, 4.1, 0.4)],
					[1.6, Vector3(-1.1, 4.3, -0.6)], [1.5, Vector3(0.2, 5.8, 0.5)], [1.3, Vector3(-0.4, 4.0, 1.2)]]
			for bl in blobs:
				var s := SphereMesh.new()
				s.radius = bl[0]; s.height = bl[0] * 1.7; s.radial_segments = 6 if is_mobile else 14; s.rings = 4 if is_mobile else 9
				crown.append_from(s, 0, Transform3D(Basis(), bl[1]))
		2: # palm
			trunk_col = Color(0.46, 0.39, 0.29)
			crown_col = Color(0.22, 0.42, 0.13)
			var pos := Vector3.ZERO
			var lean := 0.0
			for k in 5:
				var c := CylinderMesh.new()
				c.top_radius = 0.14 - k * 0.012; c.bottom_radius = 0.17 - k * 0.012; c.height = 1.45
				c.radial_segments = 7
				var b := Basis(Vector3(0, 0, 1), -lean)
				trunk.append_from(c, 0, Transform3D(b, pos + b.y * 0.7))
				pos += b.y * 1.4
				lean += 0.07
			for k in 11:
				var yaw := TAU * k / 11.0 + (0.2 if k % 2 == 0 else -0.1)
				_add_frond(crown, pos + Vector3(0, -0.1, 0), yaw, 2.6 + 0.5 * float(k % 3) / 2.0, 0.35 + 0.3 * float(k % 4) / 3.0)
		3: # bush
			trunk_col = Color(0.2, 0.15, 0.1)
			crown_col = Color(0.16, 0.30, 0.09)
			for bl in [[0.9, Vector3(0, 0.55, 0)], [0.7, Vector3(0.6, 0.45, 0.3)], [0.65, Vector3(-0.5, 0.4, -0.2)]]:
				var s := SphereMesh.new()
				s.radius = bl[0]; s.height = bl[0] * 1.4; s.radial_segments = 6 if is_mobile else 8; s.rings = 3 if is_mobile else 5
				crown.append_from(s, 0, Transform3D(Basis(), bl[1]))
			var stub := CylinderMesh.new()
			stub.top_radius = 0.05; stub.bottom_radius = 0.07; stub.height = 0.4
			trunk.append_from(stub, 0, Transform3D(Basis(), Vector3(0, 0.2, 0)))
	var mesh := trunk.commit()
	crown.commit(mesh)
	var tm := StandardMaterial3D.new()
	tm.albedo_color = trunk_col
	tm.roughness = 0.95
	mesh.surface_set_material(0, tm)
	var fm := ShaderMaterial.new()
	fm.shader = load("res://shaders/foliage.gdshader")
	fm.set_shader_parameter("cheap", is_mobile)
	fm.set_shader_parameter("base_color", Vector3(crown_col.r, crown_col.g, crown_col.b))
	fm.set_shader_parameter("crown_height", 6.5 if kind != 3 else 1.2)
	fm.set_shader_parameter("sway", 0.3 if kind == 3 else 1.0)
	fm.set_shader_parameter("lump", 0.0 if is_mobile else [0.45, 1.0, 0.0, 0.4][kind])   # vertex noise is costly on phones
	mesh.surface_set_material(1, fm)
	return mesh


## One palm frond: a tapered, V-folded leaf that arches up then droops.
func _add_frond(st: SurfaceTool, origin: Vector3, yaw: float, length: float, rise: float) -> void:
	var dir := Vector3(sin(yaw), 0, cos(yaw))
	var side := dir.cross(Vector3.UP).normalized()
	var steps := 4 if is_mobile else 10
	var prev_c := Vector3.ZERO
	var prev_l := Vector3.ZERO
	var prev_r := Vector3.ZERO
	for i in steps + 1:
		var t := float(i) / steps
		var c := origin + dir * (t * length) + Vector3.UP * (sin(t * PI * 0.55) * rise - t * t * 1.5)
		var w := 0.42 * sin(PI * minf(t * 1.15, 1.0)) + 0.03
		var fold := Vector3.UP * (-0.35 * w)
		var l := c - side * w + fold
		var r := c + side * w + fold
		if i > 0:
			for tri in [[prev_l, prev_c, c], [prev_l, c, l], [prev_c, prev_r, r], [prev_c, r, c]]:
				var n: Vector3 = (tri[1] - tri[0]).cross(tri[2] - tri[0]).normalized()
				if n.y < 0:
					n = -n
				for v in tri:
					st.set_normal(n)
					st.set_uv(Vector2(0, 0))
					st.add_vertex(v)
		prev_c = c
		prev_l = l
		prev_r = r


func _build_scatter() -> void:
	var items = JSON.parse_string(FileAccess.get_file_as_string(world_dir + "scatter.json"))
	var buckets := {0: [], 1: [], 2: [], 3: [], 4: []}
	var customs := {0: [], 1: [], 2: [], 3: [], 4: []}
	var idx := -1
	for it in items:
		idx += 1
		if is_mobile and idx % 3 != 0:
			continue   # a third of the trees/bushes on phones
		var kind := int(it[5])
		var x: float = it[0]
		var z: float = it[2]
		var y := h_at(x, z) - (0.35 if kind != 4 else 0.5)
		var sc: float = it[4]
		var b := Basis(Vector3.UP, it[3]).scaled(Vector3(sc, sc * (0.85 + 0.3 * rng.randf()), sc))
		if kind == 4:
			b = Basis(Vector3.UP, it[3]).scaled(Vector3(sc * 1.4, sc * 0.75, sc))
		buckets[kind].append(Transform3D(b, Vector3(x, y, z)))
		customs[kind].append(Color(rng.randf(), rng.randf() * rng.randf(), 0, 0))
	if "--no-trees" in OS.get_cmdline_user_args():
		return
	# One MultiMesh per 250 m tile per kind: visibility ranges apply per node, so a single
	# island-wide MultiMesh was always drawn in full (27M triangles a frame with shadows).
	const TILE := 250.0
	for kind in [0, 1, 2, 3]:
		var mesh := _tree_mesh(kind)
		var tiles := {}
		for k in buckets[kind].size():
			var t: Transform3D = buckets[kind][k]
			var key := Vector2i(int(floor(t.origin.x / TILE)), int(floor(t.origin.z / TILE)))
			if not tiles.has(key):
				tiles[key] = [[], []]
			tiles[key][0].append(t)
			tiles[key][1].append(customs[kind][k])
		for key in tiles:
			var mmi := _multimesh(mesh, null, tiles[key][0], tiles[key][1])
			mmi.visibility_range_end = 450.0 if is_mobile else 1800.0
			if is_mobile:
				mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var rock := SphereMesh.new()
	rock.radius = 1.0
	rock.height = 1.6
	rock.radial_segments = 7
	rock.rings = 4
	var rm := StandardMaterial3D.new()
	rm.albedo_color = Color(0.47, 0.45, 0.42)
	rm.roughness = 0.95
	_multimesh(rock, rm, buckets[4])


func _build_grass() -> void:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var g := RandomNumberGenerator.new()
	g.seed = 5
	for b in 7:
		var yaw := g.randf() * TAU
		var off := Vector3(g.randf_range(-0.18, 0.18), 0, g.randf_range(-0.18, 0.18))
		var hgt := g.randf_range(0.28, 0.55)
		var lean := Vector3(g.randf_range(-0.12, 0.12), 0, g.randf_range(-0.12, 0.12))
		var side := Vector3(cos(yaw), 0, sin(yaw)) * 0.025
		var a := off - side
		var c := off + side
		var tip := off + lean + Vector3(0, hgt, 0)
		var n := side.cross(Vector3.UP).normalized()
		st.set_normal(n); st.set_uv(Vector2(0, 0)); st.add_vertex(a)
		st.set_normal(n); st.set_uv(Vector2(1, 0)); st.add_vertex(c)
		st.set_normal(n); st.set_uv(Vector2(0.5, 1)); st.add_vertex(tip)
	var blade := st.commit()
	var mat := ShaderMaterial.new()
	mat.shader = load("res://shaders/grass.gdshader")

	var chunk_len := 150
	for start in range(0, n_pts, chunk_len):
		var xfs: Array[Transform3D] = []
		var cus: Array[Color] = []
		for k in (900 if is_mobile else 2600):
			var i := start + g.randi_range(0, chunk_len - 1)
			if i >= n_pts or bridge[i] == 1:
				continue
			var side := 1.0 if g.randf() < 0.5 else -1.0
			var lat := ROAD_W * 0.5 + 1.2 + pow(g.randf(), 1.8) * 38.0
			var p := pts[i] + rights[i] * lat * side + Vector3(g.randf_range(-0.6, 0.6), 0, g.randf_range(-0.6, 0.6))
			var too_close := false
			for di in [-60, -30, 30, 60]:
				var q := pts[(i + di + n_pts) % n_pts]
				if Vector2(q.x - p.x, q.z - p.z).length() < ROAD_W * 0.5 + 1.0:
					too_close = true
			if too_close:
				continue
			var y := h_at(p.x, p.z)
			if y < 1.8:
				continue
			var s := g.randf_range(0.7, 1.5)
			xfs.append(Transform3D(Basis(Vector3.UP, g.randf() * TAU).scaled(Vector3(s, s * g.randf_range(0.8, 1.3), s)), Vector3(p.x, y - 0.02, p.z)))
			cus.append(Color(g.randf(), g.randf() * g.randf(), 0, 0))
		var mmi := _multimesh(blade, mat, xfs, cus)
		mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		mmi.visibility_range_end = 220.0


# --------------------------------------------------------------------------- riders -------

func _spawn_riders() -> void:
	var roster := [
		["You", Color(0.95, 0.35, 0.05), Color(0.1, 0.1, 0.12), Color(0.95, 0.95, 0.95), 0.0, PLAYER_LANE],
		["Alex", Color(0.80, 0.08, 0.10), Color(0.75, 0.75, 0.78), Color(0.2, 0.2, 0.22), 7.0, 2.3],
		["Blair", Color(0.20, 0.55, 0.95), Color(0.95, 0.95, 0.95), Color(0.85, 0.85, 0.9), 13.5, 1.1],
		["Casey", Color(0.70, 0.05, 0.25), Color(0.15, 0.15, 0.15), Color(0.6, 0.05, 0.2), 2.2, -0.2],
		["Drew", Color(0.10, 0.55, 0.30), Color(0.9, 0.9, 0.2), Color(0.95, 0.95, 0.95), -9.0, 2.4],
		["Emery", Color(0.25, 0.25, 0.28), Color(0.85, 0.1, 0.1), Color(0.3, 0.3, 0.32), 20.0, 1.8],
		["Finley", Color(0.95, 0.80, 0.10), Color(0.1, 0.3, 0.8), Color(0.1, 0.1, 0.1), -14.0, 1.2],
	]
	if live_mode or start_online:
		roster = roster.slice(0, 1)   # only the local player; everyone else comes from zoffline
	for r in roster:
		var c := Cyclist.new()
		c.display_name = "" if r[0] == "You" else r[0]
		c.jersey = r[1]
		c.frame_color = r[2]
		c.helmet_color = r[3]
		c.jersey_accent = Color(0.97, 0.97, 0.97) if r[0] != "Emery" else Color(0.85, 0.1, 0.1)
		c.skin = [Color(0.86, 0.66, 0.53), Color(0.55, 0.38, 0.27), Color(0.72, 0.52, 0.40)][riders.size() % 3]
		c.crank = rng.randf() * TAU
		c.cadence = 84.0 + rng.randf() * 10.0
		add_child(c)
		riders.append({"node": c, "offset": r[4], "lane": r[5], "color": r[1], "lean": 0.0, "name": r[0]})
	player_dist = lap_len - 40.0 if start_dist < 0.0 else start_dist
	if follow_name != "":
		(riders[0]["node"] as Node3D).visible = false


func _place_rider(r: Dictionary, d: float, spd: float, dt: float) -> void:
	var c: Cyclist = r["node"]
	var lane: float = r["lane"]
	var p := route_at(d) + right_at(d) * lane + Vector3(0, ROAD_LIFT, 0)
	var ahead := route_at(d + 1.5) + right_at(d + 1.5) * lane
	var behind := route_at(d - 1.5) + right_at(d - 1.5) * lane
	var fwd := (ahead - behind).normalized()
	var right := fwd.cross(Vector3.UP).normalized()
	var up := right.cross(fwd)
	var target_lean := atan(spd * spd * curvature_right_at(d) / 9.81)
	r["lean"] = lerpf(r["lean"], clampf(target_lean, -0.45, 0.45), clampf(dt * 3.0, 0.0, 1.0))
	var ln: float = r["lean"]
	var up2 := up * cos(ln) + right * sin(ln)
	var right2 := right * cos(ln) - up * sin(ln)
	c.transform = Transform3D(Basis(right2, up2, -fwd), p)
	c.speed = spd
	c.tick(dt)


func _physics_power(spd: float, grade: float) -> float:
	var mass := 83.0
	var drag := 0.5 * 1.2 * 0.32 * spd * spd * spd
	var roll := 0.004 * mass * 9.81 * spd
	var climb := mass * 9.81 * grade * spd
	return maxf(drag + roll + climb, 0.0) / 0.97


func _process(dt: float) -> void:
	if not world_ready:
		return
	elapsed += dt
	if host_app != null:
		trainer.update(dt, grade_at(player_dist))   # polls the app; tells us whether a trainer is on
	if trainer.connected:
		# Real riding physics: trainer power accelerates the rider against air drag,
		# rolling resistance and gravity on the current grade.
		var g := grade_at(player_dist)
		if host_app == null:
			trainer.update(dt, g)
		var v := maxf(player_speed, 0.5)
		var drive: float = trainer.power * 0.97 / v
		var resist := 0.5 * 1.2 * 0.32 * v * v + 0.004 * RIDER_MASS * 9.81 + RIDER_MASS * 9.81 * g
		player_speed = clampf(player_speed + (drive - resist) / (RIDER_MASS + 7.0) * dt, 0.0, 25.0)
		target_speed = player_speed
		(riders[0]["node"] as Cyclist).cadence = trainer.cadence
	else:
		player_speed = lerpf(player_speed, target_speed, clampf(dt * 1.5, 0.0, 1.0))
	player_dist = fposmod(player_dist + player_speed * dt, lap_len)
	ridden_m += player_speed * dt
	_lap_bookkeeping(dt)
	if follow_name == "":
		_record(dt)
	if end_test_at > 0.0 and elapsed > end_test_at:   # test hook: --end-save-after=<s>
		end_test_at = -1.0
		_on_end_pressed()
		if not "--end-show" in OS.get_cmdline_user_args():
			_on_end_save()
	if live_mode:
		_poll_live()
		live_send_t += dt
		if rideon_test_at > 0.0 and elapsed > rideon_test_at:
			rideon_test_at = -1.0
			_give_rideon()
		if bridge_mode and follow_name == "" and live_send_t >= 0.25:
			live_send_t = 0.0
			var pw: float = trainer.power if trainer.connected else _physics_power(player_speed, grade_at(player_dist))
			var cad: float = trainer.cadence if trainer.connected else 88.0
			live_out.put_packet(JSON.stringify({"d": player_dist, "v": player_speed * 3.6, "p": int(pw), "c": cad}).to_utf8_buffer())
		zo_send_t += dt
		if zo.connected and follow_name == "" and zo_send_t >= 0.5:
			zo_send_t = 0.0
			var pw2: float = trainer.power if trainer.connected else _physics_power(player_speed, grade_at(player_dist))
			zo.send_state(_my_state(pw2, trainer.cadence if trainer.connected else 88.0))
	for k in riders.size():
		var r: Dictionary = riders[k]
		if r.get("live", false):
			_advance_live(r, dt)
			_place_rider(r, r["d_render"], r["speed"], dt)
			continue
		var off: float = r["offset"]
		var d := player_dist + off + (0.0 if k == 0 else sin(elapsed * 0.23 + k * 1.7) * 1.2)
		_place_rider(r, d, player_speed, dt)
	_update_camera(dt)
	_update_hud()
	if rideon_toast_t > 0.0:
		rideon_toast_t -= dt
		if rideon_toast_t <= 0.0:
			rideon_toast.visible = false


# ----------------------------------------------------------------------------- live -------

func _poll_live() -> void:
	var packets := []
	while live_udp.get_available_packet_count() > 0:
		packets.append(JSON.parse_string(live_udp.get_packet().get_string_from_utf8()))
	var direct = zo.take_packet()
	if direct != null:
		packets.append(direct)
	for data in packets:
		if typeof(data) != TYPE_DICTIONARY or not data.has("riders"):
			continue
		live_last_packet = elapsed
		if data.has("me"):
			my_name = str(data["me"])
		for ro in data.get("rideons", []):
			print("ride-on received from ", ro["from"])
			rideons_received += 1
			_show_toast("RIDE ON!  from %s" % str(ro["from"]))
		for rd in data["riders"]:
			_apply_live(rd)
	live_log_t += get_process_delta_time()
	if live_log_t > 10.0:
		live_log_t = 0.0
		var names := []
		for r in riders:
			if r.get("live", false):
				names.append("%s (%s)" % [r["name"], fmt_gap(fposmod(float(r["d_render"]) - player_dist + lap_len * 0.5, lap_len) - lap_len * 0.5)])
		print("live: I am %s, seeing %d: %s" % [my_name, names.size(), ", ".join(names)])
	# Drop riders zoffline stopped reporting.
	for id in live_by_id.keys():
		var r: Dictionary = live_by_id[id]
		if elapsed - float(r["seen"]) > LIVE_TIMEOUT_S:
			if r == follow_r:
				follow_r = {}
			(r["node"] as Node).queue_free()
			riders.erase(r)
			live_by_id.erase(id)


## Nearest route index to a world position; searches near `hint` when we already know roughly
## where the rider is, so the figure-8 crossing can't make anyone jump to the other road.
func _nearest_index(p: Vector3, hint: int) -> int:
	var best := 0
	var best_d := INF
	var lo := 0
	var hi := n_pts
	if hint >= 0:
		lo = hint - 120
		hi = hint + 120
	for k in range(lo, hi):
		var i := posmod(k, n_pts)
		var q := pts[i]
		var dd := (q.x - p.x) * (q.x - p.x) + (q.z - p.z) * (q.z - p.z)
		if dd < best_d:
			best_d = dd
			best = i
	if hint >= 0 and best_d > 60.0 * 60.0:
		return _nearest_index(p, -1)   # lost track (teleport/restart): search everywhere
	return best


func _apply_live(rd: Dictionary) -> void:
	var id := int(rd["id"])
	var gp := Vector3(float(rd["x"]) * 0.01 - live_origin.x, 0.0, float(rd["z"]) * 0.01 - live_origin.y)
	var r: Dictionary = live_by_id.get(id, {})
	if r.is_empty():
		var c := _cyclist_for_account(id)
		var col: Color = c.jersey
		c.display_name = str(rd["name"])
		add_child(c)
		r = {"node": c, "live": true, "id": id, "name": str(rd["name"]), "color": col, "lean": 0.0,
			"lane": 0.7 + float(id % 5) * 0.45, "idx": -1, "d_target": 0.0, "d_render": 0.0,
			"t_change": elapsed, "speed": 0.0, "power": 0, "seen": elapsed}
		live_by_id[id] = r
		riders.append(r)
		if follow_name != "" and follow_r.is_empty() and follow_name in str(rd["name"]).to_lower():
			follow_r = r
			cam_snap = true
	r["seen"] = elapsed
	r["power"] = int(rd.get("power", 0))
	# names can arrive after the rider does (looked up asynchronously) - keep them current
	var nm := str(rd.get("name", r["name"]))
	if nm != str(r["name"]):
		r["name"] = nm
		for ch in (r["node"] as Node).get_children():
			if ch is Label3D:
				(ch as Label3D).text = nm
	var idx := _nearest_index(gp, int(r["idx"]))
	var along := (gp - Vector3(pts[idx].x, 0, pts[idx].z)).dot(heading_at(float(idx)))
	var d := fposmod(float(idx) + along, lap_len)
	if int(r["idx"]) < 0:
		r["d_target"] = d
		r["d_render"] = d
	else:
		var prev: float = r["d_target"]
		var delta := fposmod(d - fposmod(prev, lap_len) + lap_len * 0.5, lap_len) - lap_len * 0.5
		if absf(delta) > 0.05:
			var since := elapsed - float(r["t_change"])
			if since > 0.05:
				r["speed"] = lerpf(float(r["speed"]), clampf(delta / since, 0.0, 30.0), 0.6)
			r["d_target"] = prev + delta
			r["t_change"] = elapsed
			if rd.has("wt"):
				# predict from when the rider SENT this position, at the speed they reported -
				# predicting from when we happened to receive it left riders ~1 s behind
				r["wt"] = int(rd["wt"])
				if float(rd.get("speed", 0.0)) > 0.1:
					r["speed"] = float(rd["speed"])
	r["idx"] = idx
	(r["node"] as Cyclist).cadence = 80.0 + clampf(float(r["power"]) / 20.0, 0.0, 15.0)


## Dead-reckon between server updates and ease toward the latest known position.
func _advance_live(r: Dictionary, dt: float) -> void:
	var spd: float = r["speed"]
	var age := minf(elapsed - float(r["t_change"]), 1.5)
	if r.has("wt"):
		age = clampf((zo.world_time_ms() - int(r["wt"])) / 1000.0, 0.0, 2.0)
	var predicted: float = float(r["d_target"]) + spd * age
	var dr: float = r["d_render"]
	var err := predicted - dr
	if absf(err) > 60.0:
		dr = predicted
	else:
		dr += spd * dt + err * clampf(dt * 2.0, 0.0, 1.0)
	r["d_render"] = dr
	(r["node"] as Cyclist).cadence = 0.0 if spd < 0.5 else (r["node"] as Cyclist).cadence


# --------------------------------------------------------------------------- camera -------

func _build_camera() -> void:
	cam = Camera3D.new()
	cam.fov = 60.0
	cam.near = 0.05
	cam.far = 7000.0
	add_child(cam)
	cam.current = true


func _focus_dist() -> float:
	return float(follow_r["d_render"]) if not follow_r.is_empty() else player_dist


func _update_camera(dt: float) -> void:
	var c: Cyclist = riders[0]["node"] if follow_r.is_empty() else follow_r["node"]
	var rp := c.global_position
	var fwd := heading_at(_focus_dist())
	var right := fwd.cross(Vector3.UP).normalized()
	var want_pos: Vector3
	var look: Vector3
	match CAM_MODES[cam_mode]:
		"chase":
			var back := (-fwd).rotated(Vector3.UP, cam_yaw)
			want_pos = rp + back * cam_dist + Vector3(0, 1.38 + cam_pitch, 0)
			look = rp + fwd * 2.0 + Vector3(0, 1.0, 0)
		"side":
			want_pos = rp + right * 2.6 + fwd * 0.9 + Vector3(0, 0.95, 0)
			look = rp + Vector3(0, 0.85, 0) - fwd * 0.2
		"front":
			want_pos = rp + fwd * 7.5 + right * 1.6 + Vector3(0, 1.35, 0)
			look = rp - fwd * 6.0 + Vector3(0, 0.9, 0)
		"high":
			want_pos = rp - fwd * 35.0 - right * 22.0 + Vector3(0, 22.0, 0)
			look = rp + fwd * 30.0
		"water":
			want_pos = rp + right * 26.0 + fwd * 16.0
			want_pos.y = 1.4
			look = rp + Vector3(0, 0.8, 0) - fwd * 4.0
	var ground := maxf(h_at(want_pos.x, want_pos.z), 0.0) + 0.6
	if want_pos.y < ground and CAM_MODES[cam_mode] != "water":
		want_pos.y = ground
	# Smooth the camera's offset *relative to the rider*, not its world position - smoothing the
	# world position makes it trail ~v/k metres behind at speed (2+ m at 34 km/h).
	var want_off := want_pos - rp
	if cam_snap:
		cam_off = want_off
		cam_snap = false
	else:
		cam_off = cam_off.lerp(want_off, clampf(dt * 3.0, 0.0, 1.0))
	cam.global_position = rp + cam_off
	cam.look_at(look, Vector3.UP)


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo:
		match event.keycode:
			KEY_C:
				_cycle_camera()
			KEY_W:
				target_speed = minf(target_speed + 1.0, 20.0)
			KEY_S:
				target_speed = maxf(target_speed - 1.0, 0.0)
			KEY_T:
				_toggle_trainer()
			KEY_F:
				fps_label.visible = not fps_label.visible
			KEY_R:
				if live_mode:
					_give_rideon()
			KEY_ESCAPE:
				get_tree().quit()
	elif event is InputEventMouseButton:
		if event.button_index == MOUSE_BUTTON_RIGHT:
			orbiting = event.pressed
		elif event.button_index == MOUSE_BUTTON_WHEEL_UP:
			cam_dist = maxf(cam_dist - 0.5, 1.8)
		elif event.button_index == MOUSE_BUTTON_WHEEL_DOWN:
			cam_dist = minf(cam_dist + 0.5, 30.0)
	elif event is InputEventMouseMotion and orbiting:
		cam_yaw -= event.relative.x * 0.005
		cam_pitch = clampf(cam_pitch - event.relative.y * 0.02, -1.5, 12.0)


# ------------------------------------------------------------------------------ HUD -------

func _panel(pos: Vector2, sz: Vector2) -> Panel:
	var p := Panel.new()
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(0.04, 0.06, 0.09, 0.62)
	sb.set_corner_radius_all(10)
	p.add_theme_stylebox_override("panel", sb)
	p.position = pos
	p.size = sz
	return p


func _label(parent: Node, text: String, pos: Vector2, fsize: int, col := Color.WHITE) -> Label:
	var l := Label.new()
	l.text = text
	l.position = pos
	l.add_theme_font_size_override("font_size", fsize)
	l.add_theme_color_override("font_color", col)
	l.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.5))
	l.add_theme_constant_override("outline_size", 4)
	parent.add_child(l)
	return l


func _build_hud() -> void:
	var layer := CanvasLayer.new()
	add_child(layer)
	var left := _panel(Vector2(20, 20), Vector2(250, 200))
	layer.add_child(left)
	hud_power = _label(left, "0 W", Vector2(18, 8), 44, Color(1.0, 0.85, 0.3))
	hud_speed = _label(left, fmt_speed(0.0), Vector2(18, 64), 30)
	hud_grade = _label(left, "0.0 %", Vector2(18, 110), 24, Color(0.75, 0.85, 1.0))
	hud_cadence = _label(left, "", Vector2(18, 148), 24, Color(0.8, 1.0, 0.8))
	var top := _panel(Vector2(1600 * 0.5 - 170, 20), Vector2(340, 64))
	layer.add_child(top)
	hud_dist = _label(top, fmt_dist(0.0), Vector2(18, 12), 30)
	hud_time = _label(top, "0:00", Vector2(220, 12), 30)
	minimap = load("res://scripts/minimap.gd").new()
	minimap.position = Vector2(1600 - 300, 20)
	minimap.size = Vector2(280, 280)
	layer.add_child(minimap)
	var xz := PackedVector2Array()
	for p in pts:
		xz.append(Vector2(p.x, p.z))
	minimap.set_route(xz)
	if not osm_data.is_empty() and ground_texture != null:
		var g: Dictionary = osm_data["ground"]
		var water := []
		for pond in osm_data["water"]:
			var poly := PackedVector2Array()
			for p in pond["pts"]:
				poly.append(Vector2(p[0], p[1]))
			water.append(poly)
		var rivers := []
		for rv in osm_data["rivers"]:
			var line := PackedVector2Array()
			for p in rv["pts"]:
				line.append(Vector2(p[0], p[2]))
			rivers.append([line, rv["w"]])
		minimap.set_layers(ground_texture, Rect2(g["x0"], g["z0"], g["w"], g["h"]), osm_data["roads"], water, rivers)
	var help := _label(layer, "W/S speed   C camera   T trainer   right-drag orbit   wheel zoom", Vector2(22, 860), 18, Color(1, 1, 1, 0.75))
	help.visible = not is_mobile
	fps_label = _label(layer, "", Vector2(22, 830), 18, Color(1, 1, 1, 0.75))
	_label(layer, "build " + _build_version(), Vector2(22, 806), 14, Color(1, 1, 1, 0.45))
	fps_label.visible = is_mobile
	_build_touch_ui(layer)
	help.name = "Help"
	if not osm_data.is_empty():
		_label(layer, str(osm_data.get("attribution", "")), Vector2(1600 - 330, 868), 15, Color(1, 1, 1, 0.7))
	roster_panel = _panel(Vector2(1600 - 360, 312), Vector2(340, 60))
	layer.add_child(roster_panel)
	roster_text = RichTextLabel.new()
	roster_text.bbcode_enabled = true
	roster_text.fit_content = true
	roster_text.scroll_active = false
	roster_text.autowrap_mode = TextServer.AUTOWRAP_OFF
	roster_text.position = Vector2(14, 10)
	roster_text.size = Vector2(316, 40)
	roster_text.add_theme_font_size_override("normal_font_size", 16)
	roster_panel.add_child(roster_text)
	live_status = _label(layer, "", Vector2(1600 * 0.5 - 170, 92), 18, Color(1, 1, 1, 0.85))


# ------------------------------------------------------------------------------ units ---

func fmt_speed(mps: float) -> String:
	return ("%.1f mph" % (mps * 2.23694)) if imperial else ("%.1f km/h" % (mps * 3.6))


func fmt_dist(m: float) -> String:
	return ("%.2f mi" % (m / 1609.344)) if imperial else ("%.2f km" % (m / 1000.0))


## Gap to another rider: feet up close, miles further out (metres/km in metric).
func fmt_gap(m: float) -> String:
	if imperial:
		var ft := m * 3.28084
		return ("%+d ft" % int(ft)) if absf(ft) < 528.0 else ("%+.2f mi" % (m / 1609.344))
	return ("%+d m" % int(m)) if absf(m) < 1000.0 else ("%+.2f km" % (m / 1000.0))


func _show_loading() -> void:
	loading_layer = CanvasLayer.new()
	add_child(loading_layer)
	var bg := ColorRect.new()
	bg.color = Color(0.06, 0.08, 0.11)
	bg.size = Vector2(1600, 900)
	loading_layer.add_child(bg)
	var world_name := world_dir.trim_suffix("/").get_file().replace("_", " ").capitalize()
	if world_name == "Data":
		world_name = "Eafoamsay Ircuitcay"
	_label(loading_layer, "Open Ride", Vector2(640, 330), 64, Color(1.0, 0.55, 0.15))
	_label(loading_layer, "Loading %s…" % world_name, Vector2(640, 420), 32)


func _touch_button(parent: Node, text: String, pos: Vector2, sz: Vector2, cb: Callable) -> Button:
	var b := Button.new()
	b.text = text
	b.position = pos
	b.size = sz
	b.focus_mode = Control.FOCUS_NONE
	b.add_theme_font_size_override("font_size", 26)
	for state in ["normal", "hover", "pressed"]:
		var sb := StyleBoxFlat.new()
		sb.bg_color = Color(0.04, 0.06, 0.09, 0.72) if state != "pressed" else Color(0.95, 0.5, 0.12, 0.85)
		sb.set_corner_radius_all(14)
		b.add_theme_stylebox_override(state, sb)
	b.pressed.connect(cb)
	parent.add_child(b)
	return b


func _build_touch_ui(layer: CanvasLayer) -> void:
	var y := 900.0 - 110.0
	_touch_button(layer, "Trainer", Vector2(1600 - 650, y), Vector2(170, 86), func(): trainer_panel.visible = not trainer_panel.visible)
	rideon_btn = _touch_button(layer, "Ride On", Vector2(1600 - 850, y), Vector2(185, 86), _give_rideon)
	rideon_btn.visible = live_mode
	_touch_button(layer, "Server", Vector2(1600 - 1040, y), Vector2(175, 86), func(): server_panel.visible = not server_panel.visible)
	_touch_button(layer, "End ride", Vector2(1600 - 1250, y), Vector2(195, 86), _on_end_pressed)
	_build_end_panel(layer)
	_build_server_panel(layer)
	rideon_toast = _label(layer, "", Vector2(560, 160), 34, Color(1.0, 0.75, 0.2))
	rideon_toast.visible = false
	_touch_button(layer, "Camera", Vector2(1600 - 465, y), Vector2(150, 86), _cycle_camera)
	_touch_button(layer, "−", Vector2(1600 - 300, y), Vector2(130, 86), func(): target_speed = maxf(target_speed - 1.0, 0.0))
	_touch_button(layer, "+", Vector2(1600 - 155, y), Vector2(130, 86), func(): target_speed = minf(target_speed + 1.0, 20.0))

	trainer_panel = _panel(Vector2(800 - 330, 230), Vector2(660, 380))
	trainer_panel.visible = false
	layer.add_child(trainer_panel)
	_label(trainer_panel, "Trainer", Vector2(30, 20), 40, Color(1.0, 0.85, 0.3))
	var note := _label(trainer_panel, ("Your trainer and heart-rate strap come from Oath Strong:\npair them there (Profile > Devices). With none paired you\ncan ride with Oath Strong's simulated trainer."
			if host_app != null else "Bluetooth trainers are coming. For now you can ride\nwith a simulated test trainer: a virtual rider around\n200 W who pushes on climbs and surges now and then."),
			Vector2(30, 80), 22, Color(1, 1, 1, 0.85))
	note.autowrap_mode = TextServer.AUTOWRAP_OFF
	var connect_btn := _touch_button(trainer_panel, "Use simulated trainer" if host_app != null else "Connect test trainer",
			Vector2(30, 210), Vector2(390, 80), _toggle_trainer)
	trainer_btn_label = Label.new()   # holds the button text state for _toggle_trainer
	trainer_btn_label.set_meta("button", connect_btn)
	_touch_button(trainer_panel, "Close", Vector2(450, 210), Vector2(180, 80), func(): trainer_panel.visible = false)
	trainer_status = _label(trainer_panel, "Not connected", Vector2(30, 310), 22, Color(0.75, 0.85, 1.0))


## Our PlayerState for zoffline. On a real Zwift route we send Zwift's own road positions
## (so real Zwift clients draw us on the road); on our own worlds, world metres on course 250.
func _my_state(pw: float, cad: float) -> Dictionary:
	var s := {"distance": int(ridden_m), "speed_mps": player_speed, "power": int(pw), "cadence_rpm": cad}
	if zroute != null:
		s.merge(zroute.state_at(player_dist * zroute.total / lap_len))
		s["world"] = 6
		s["route"] = zroute.route_id
	else:
		var p := route_at(player_dist)
		s.merge({"x": p.x * 100.0, "y": p.y * 100.0, "z": p.z * 100.0, "roadTime": maxi(1, int(player_dist * 10.0)),
			"roadPosition": 0, "f19": (393299 & ~0xFF0000) | (OWN_COURSE << 16) | 4, "aux3": 16828703,
			"heading": 0, "world": OWN_COURSE, "route": 0})
	return s


## Post a lap to zoffline (same leaderboard as the real client) each time we cross the line.
func _lap_bookkeeping(dt: float) -> void:
	var pw: float = trainer.power if trainer.connected else _physics_power(player_speed, grade_at(player_dist))
	lap_energy += pw * dt
	var crossed := prev_lap_dist > lap_len * 0.8 and player_dist < lap_len * 0.2
	prev_lap_dist = player_dist
	if not crossed:
		return
	if lap_start_t >= 0.0 and zo.connected and zroute != null and zroute.lap_segment_id != 0:
		var secs := elapsed - lap_start_t
		zo.post_lap(zroute.lap_segment_id, int(secs * 1000.0), int(lap_energy / maxf(secs, 1.0)))
		_show_toast("Lap: %d:%02d" % [int(secs) / 60, int(secs) % 60])
	lap_start_t = elapsed
	lap_energy = 0.0


## Give a ride-on to the nearest live rider (by gap along the route).
func _give_rideon() -> void:
	var best: Dictionary = {}
	var best_gap := INF
	for r in riders:
		if not r.get("live", false):
			continue
		var gap := absf(fposmod(float(r["d_render"]) - player_dist + lap_len * 0.5, lap_len) - lap_len * 0.5)
		if gap < best_gap:
			best_gap = gap
			best = r
	if best.is_empty():
		_show_toast("Nobody nearby to give a ride-on to")
		return
	if zo.connected:
		zo.give_rideon(int(best["id"]))
	else:
		live_out.put_packet(JSON.stringify({"rideon_to": int(best["id"])}).to_utf8_buffer())
	_show_toast("You gave %s a ride-on" % str(best["name"]))


func _show_toast(text: String) -> void:
	if rideon_toast == null:
		return
	rideon_toast.text = text
	rideon_toast.visible = true
	rideon_toast_t = 4.0


# --------------------------------------------------------------------------- server ---

func _build_server_panel(layer: CanvasLayer, start_screen := false) -> void:
	server_panel = _panel(Vector2(800 - 390, 70 if not start_screen else 150), Vector2(780, 700))
	server_panel.visible = start_screen
	layer.add_child(server_panel)
	_label(server_panel, "Ride" if start_screen else "zoffline server", Vector2(30, 18), 38, Color(1.0, 0.85, 0.3))
	var rows := [["host", "Server address", "e.g. 192.168.1.20", false], ["https_port", "HTTPS port", "443", false],
		["tcp_port", "TCP port", "3025", false], ["udp_port", "UDP port", "3024", false],
		["username", "Username", "you@example.com", false], ["password", "Password", "", true]]
	var yy := 82.0
	for row in rows:
		_label(server_panel, row[1], Vector2(30, yy + 8), 22, Color(1, 1, 1, 0.85))
		var e := LineEdit.new()
		e.position = Vector2(250, yy)
		e.size = Vector2(500, 50)
		e.placeholder_text = row[2]
		e.secret = row[3]
		e.add_theme_font_size_override("font_size", 22)
		var default_val: String = row[2] if row[0].ends_with("port") else ""
		e.text = str(settings.get_value("server", row[0], default_val))
		server_panel.add_child(e)
		server_fields[row[0]] = e
		e.text_changed.connect(func(_t: String): _save_server_fields(false))
		yy += 62.0
	_label(server_panel, "World", Vector2(30, yy + 8), 22, Color(1, 1, 1, 0.85))
	world_select = OptionButton.new()
	world_select.position = Vector2(250, yy)
	world_select.size = Vector2(500, 50)
	world_select.add_theme_font_size_override("font_size", 22)
	world_select.add_item("Eafoamsay Ircuitcay (rides with Zwift)")
	world_select.add_item("Central Park (our own world)")
	world_select.selected = 1 if world_dir.contains("central_park") else 0
	world_select.disabled = not FileAccess.file_exists("res://data/route.json")
	world_select.item_selected.connect(func(_i: int): _save_server_fields(false))
	server_panel.add_child(world_select)
	server_status = _label(server_panel, "Not connected", Vector2(30, yy + 72), 22, Color(0.75, 0.85, 1.0))
	if start_screen:
		server_status.text = "Ride offline with a pretend group, or connect to your zoffline server"
		_touch_button(server_panel, "Connect & ride", Vector2(30, 600), Vector2(330, 80), func(): start_chosen.emit("online"))
		_touch_button(server_panel, "Ride offline", Vector2(380, 600), Vector2(370, 80), func(): start_chosen.emit("offline"))
		return
	_touch_button(server_panel, "Connect", Vector2(30, 600), Vector2(240, 80), _on_connect_pressed)
	_touch_button(server_panel, "Disconnect", Vector2(285, 600), Vector2(240, 80), _on_disconnect_pressed)
	_touch_button(server_panel, "Close", Vector2(540, 600), Vector2(210, 80), func(): server_panel.visible = false)


func _on_disconnect_pressed() -> void:
	zo.disconnect_server()
	server_status.text = "Disconnected"


func _save_server_fields(world_too := true) -> void:
	for k in server_fields:
		settings.set_value("server", k, (server_fields[k] as LineEdit).text.strip_edges())
	# in the ride, the world picker only takes effect on Connect (which reloads), so save it then
	if world_too or not world_ready:
		settings.set_value("server", "world", "central_park" if world_select.selected == 1 else "eafoamsay")
	_save_settings()


func _save_settings() -> void:
	var err := settings.save(settings_path)
	if err != OK:
		push_warning("could not save settings: %s" % error_string(err))
		_show_toast("Couldn't save settings (%s)" % error_string(err))


## Start screen: choose the world, then ride offline or connect. Nothing connects by itself.
func _build_version() -> String:
	var v := FileAccess.get_file_as_string("res://version.txt").strip_edges()
	return v if not v.is_empty() else "dev"


func _start_menu() -> String:
	var layer := CanvasLayer.new()
	add_child(layer)
	var bg := ColorRect.new()
	bg.color = Color(0.06, 0.08, 0.11)
	bg.size = Vector2(1600, 900)
	layer.add_child(bg)
	_label(layer, "Open Ride", Vector2(410, 50), 64, Color(1.0, 0.55, 0.15))
	_label(layer, "build " + _build_version(), Vector2(1160, 80), 20, Color(1, 1, 1, 0.5))
	_build_server_panel(layer, true)
	for a in OS.get_cmdline_user_args():   # test hook: --menu-choice=offline|online
		if a.begins_with("--menu-choice="):
			start_chosen.emit.call_deferred(a.substr(14))
	var mode: String = await start_chosen
	_save_server_fields()
	if world_select.selected == 1 or not FileAccess.file_exists("res://data/route.json"):
		world_dir = "res://worlds/central_park/"
	else:
		world_dir = "res://data/"
	layer.queue_free()
	return mode


func _on_connect_pressed() -> void:
	var have := "central_park" if world_dir.contains("central_park") else "eafoamsay"
	_save_server_fields()
	if str(settings.get_value("server", "world")) != have:
		# a different world means rebuilding everything: back to the start screen
		get_tree().reload_current_scene()
		return
	_connect_from_settings()


func _connect_from_settings() -> void:
	zo.host = str(settings.get_value("server", "host", ""))
	zo.https_port = int(settings.get_value("server", "https_port", "443"))
	zo.tcp_port = int(settings.get_value("server", "tcp_port", "3025"))
	zo.udp_port = int(settings.get_value("server", "udp_port", "3024"))
	zo.username = str(settings.get_value("server", "username", ""))
	zo.password = str(settings.get_value("server", "password", ""))
	if await zo.connect_server():
		_go_live()
		server_panel.visible = false


## Kit for an account, derived from its player id - every client computes the same one, so
## you look the same on your screen as on everyone else's.
func _cyclist_for_account(id: int) -> Cyclist:
	var c := Cyclist.new()
	var col: Color = LIVE_COLORS[id % LIVE_COLORS.size()]
	c.jersey = col
	c.frame_color = [Color(0.1, 0.1, 0.12), Color(0.8, 0.8, 0.82), Color(0.75, 0.1, 0.1)][id % 3]
	c.helmet_color = [Color(0.95, 0.95, 0.95), col, Color(0.1, 0.1, 0.1)][(id / 3) % 3]
	c.skin = [Color(0.86, 0.66, 0.53), Color(0.55, 0.38, 0.27), Color(0.72, 0.52, 0.40)][(id / 2) % 3]
	c.crank = rng.randf() * TAU
	return c


## Switch from the pretend group to real riders from zoffline.
func _go_live() -> void:
	live_mode = true
	for k in range(riders.size() - 1, 0, -1):
		var r: Dictionary = riders[k]
		if not r.get("live", false):
			(r["node"] as Node).queue_free()
			riders.remove_at(k)
	rideon_btn.visible = true
	lap_start_t = -1.0
	# wear this account's kit (the same colours other riders see us in)
	var me: Dictionary = riders[0]
	var old: Node3D = me["node"]
	var c := _cyclist_for_account(zo.player_id)
	c.transform = old.transform
	add_child(c)
	old.queue_free()
	me["node"] = c
	me["color"] = c.jersey


## Latitude/longitude of a point on the route: OSM worlds know their real origin; same
## equirectangular projection as tools/build_osm_world.py (x east, z south, metres).
func latlon_at(d: float) -> Vector2:
	var p := route_at(d)
	var ky := 111320.0
	var kx := ky * cos(deg_to_rad(geo_origin.x))
	return Vector2(geo_origin.x - p.z / ky, geo_origin.y + p.x / kx)


func _world_name() -> String:
	var n := world_dir.trim_suffix("/").get_file().replace("_", " ").capitalize()
	return "Eafoamsay Ircuitcay" if n == "Data" else n


func _record(dt: float) -> void:
	var now := Time.get_unix_time_from_system()
	if rec_start_unix == 0.0:
		rec_start_unix = now
		rec_next = now
	var pw: float = trainer.power if trainer.connected else _physics_power(player_speed, grade_at(player_dist))
	var cad: float = (trainer.cadence if trainer.connected else 88.0) if player_speed > 0.5 else 0.0
	if player_speed > 0.5:
		rec_moving_s += dt
		rec_energy += pw * dt
		rec_cad_sum += cad * dt
	rec_max_power = maxf(rec_max_power, pw)
	rec_max_speed = maxf(rec_max_speed, player_speed)
	var alt := route_at(player_dist).y
	if not is_nan(rec_last_alt) and alt > rec_last_alt:
		rec_ascent += alt - rec_last_alt
	rec_last_alt = alt
	if now >= rec_next:
		rec_next = floorf(now) + 1.0
		var ll := latlon_at(player_dist)
		var hr: int = trainer.heart_rate if "heart_rate" in trainer else 0
		rec_samples.append({"t": floorf(now), "dist": ridden_m, "speed": player_speed, "power": pw, "cadence": cad,
			"alt": alt, "lat": ll.x, "lon": ll.y, "hr": hr})


func _ride_summary() -> Dictionary:
	var mv := maxf(rec_moving_s, 0.001)
	return {"start": rec_start_unix, "end": Time.get_unix_time_from_system(), "moving_s": rec_moving_s,
		"dist": ridden_m, "avg_speed": ridden_m / mv, "max_speed": rec_max_speed,
		"avg_power": rec_energy / mv, "max_power": rec_max_power, "avg_cadence": rec_cad_sum / mv,
		"ascent": rec_ascent}


func _fmt_time(s: float) -> String:
	var t := int(s)
	return ("%d:%02d:%02d" % [t / 3600, (t / 60) % 60, t % 60]) if t >= 3600 else ("%d:%02d" % [t / 60, t % 60])


func _build_end_panel(layer: CanvasLayer) -> void:
	end_panel = _panel(Vector2(800 - 390, 150), Vector2(780, 560))
	end_panel.visible = false
	layer.add_child(end_panel)
	_label(end_panel, "End ride", Vector2(30, 18), 40, Color(1.0, 0.85, 0.3))
	end_stats = _label(end_panel, "", Vector2(30, 90), 28, Color(1, 1, 1, 0.95))
	end_status = _label(end_panel, "", Vector2(30, 340), 22, Color(0.75, 0.85, 1.0))
	end_buttons = [
		_touch_button(end_panel, "Save", Vector2(30, 440), Vector2(220, 86), _on_end_save),
		_touch_button(end_panel, "Discard", Vector2(270, 440), Vector2(220, 86), _on_end_discard),
		_touch_button(end_panel, "Keep riding", Vector2(510, 440), Vector2(240, 86), func(): end_panel.visible = false)]


func _on_end_pressed() -> void:
	end_snapshot = {"summary": _ride_summary(), "samples": rec_samples.duplicate()}
	var s: Dictionary = end_snapshot["summary"]
	end_stats.text = "%s  ·  %s\n%s moving  ·  avg %s\navg %d W  ·  max %d W\nclimbed %s" % [
		_world_name(), fmt_dist(float(s["dist"])), _fmt_time(float(s["moving_s"])), fmt_speed(float(s["avg_speed"])),
		int(s["avg_power"]), int(s["max_power"]), _fmt_climb(float(s["ascent"]))]
	var where := "adds the ride to your Oath Strong activities" if host_app != null else "keeps a .fit file of the ride on this device"
	end_status.text = ("Save sends the ride to your zoffline server (activity + ghost) and\n%s." % where
			if zo.connected else "Save %s." % where)
	(end_buttons[1] as Button).text = "Discard"
	for b in end_buttons:
		(b as Button).disabled = false
	end_panel.visible = true


func _fmt_climb(m: float) -> String:
	return ("%d ft" % roundi(m * 3.28084)) if imperial else ("%d m" % roundi(m))


func _on_end_discard() -> void:
	var b: Button = end_buttons[1]
	if b.text == "Discard":
		b.text = "Really?"   # second tap discards
		return
	_leave_ride()


func _on_end_save() -> void:
	for b in end_buttons:
		(b as Button).disabled = true
	var s: Dictionary = end_snapshot["summary"]
	var samples: Array = end_snapshot["samples"]
	var fit: PackedByteArray = FitWriter.new().build(samples, s)
	var fname := "ride-%s.fit" % Time.get_datetime_string_from_unix_time(int(s["start"])).replace(":", "-")
	DirAccess.make_dir_recursive_absolute("user://rides")
	var f := FileAccess.open("user://rides/" + fname, FileAccess.WRITE)
	var local_ok := f != null
	if f:
		f.store_buffer(fit)
		f.close()
	var msg := ("Saved to your Oath Strong activities." if host_app != null else "Saved on this device.") if local_ok \
			else "Couldn't save a copy on this device."
	if zo.connected:
		end_status.text = "Saving to zoffline…"
		var course := 6 if zroute != null else OWN_COURSE
		var id: int = await zo.save_activity("Open Ride - " + _world_name(), course, s, fit)
		msg = ("Saved to zoffline (activity %d). " % id if id > 0 else "Couldn't save to zoffline. ") + msg
	end_status.text = msg
	print("end ride: ", msg)
	await get_tree().create_timer(2.5).timeout
	if host_app != null and local_ok:
		if zo.connected:
			zo.disconnect_server()
		host_app.rideFinished(ProjectSettings.globalize_path("user://rides/" + fname), "Open Ride - " + _world_name())
		return
	_leave_ride()


func _leave_ride() -> void:
	if zo.connected:
		zo.disconnect_server()
	if host_app != null:
		host_app.closeRide()   # back to Oath Strong
		return
	get_tree().reload_current_scene()   # back to the start screen


func _notification(what: int) -> void:
	# Android back button: offer End ride (save/discard) rather than dropping the ride
	if what == NOTIFICATION_WM_GO_BACK_REQUEST:
		if not world_ready:
			if host_app != null:
				host_app.closeRide()
			return
		if end_panel != null and not end_panel.visible:
			_on_end_pressed()


func _cycle_camera() -> void:
	cam_mode = (cam_mode + 1) % CAM_MODES.size()
	cam_snap = true
	settings.set_value("prefs", "camera", cam_mode)
	_save_settings()


func _toggle_trainer() -> void:
	var b: Button = trainer_btn_label.get_meta("button")
	if trainer.connected:
		trainer.disconnect_trainer()
		b.text = "Use simulated trainer" if host_app != null else "Connect test trainer"
		trainer_status.text = "Not connected"
		hud_cadence.text = ""
		target_speed = player_speed
	else:
		trainer.connect_trainer()
		b.text = "Disconnect"
		trainer_status.text = "Test trainer connected"
	settings.set_value("prefs", "test_trainer", trainer.connected)
	_save_settings()


func _update_hud() -> void:
	if fps_label.visible:
		var tris := RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_PRIMITIVES_IN_FRAME)
		var draws := RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_DRAW_CALLS_IN_FRAME)
		fps_label.text = "%d fps  ·  %.1fM tris  ·  %d draws" % [Engine.get_frames_per_second(), tris / 1000000.0, draws]
		if "--stats" in OS.get_cmdline_user_args() and Engine.get_process_frames() % 120 == 0:
			print("stats: ", fps_label.text)
	var fd := _focus_dist()
	var g := grade_at(fd)
	if follow_r.is_empty() and trainer.connected:
		hud_power.text = "%d W" % int(trainer.power)
		hud_cadence.text = "%d rpm" % int(trainer.cadence)
		hud_speed.text = fmt_speed(player_speed)
		trainer_status.text = "%s  ·  %d W  ·  %d rpm" % ["Trainer connected" if host_app != null else "Test trainer connected", int(trainer.power), int(trainer.cadence)]
	elif follow_r.is_empty():
		hud_power.text = "%d W" % int(_physics_power(player_speed, g))
		hud_speed.text = fmt_speed(player_speed)
	else:
		hud_power.text = "%d W" % int(follow_r["power"])
		hud_speed.text = fmt_speed(float(follow_r["speed"]))
	hud_grade.text = "%+.1f %%  grade" % (g * 100.0)
	hud_dist.text = fmt_dist(fd)
	hud_time.text = "%d:%02d" % [int(elapsed) / 60, int(elapsed) % 60]
	var xs: Array = []
	var cs: Array = []
	for r in riders:
		var c: Cyclist = r["node"]
		xs.append(Vector2(c.global_position.x, c.global_position.z))
		cs.append(r["color"])
	minimap.rider_xz = xs
	minimap.rider_colors = cs
	minimap.redraw_dots()
	_update_roster()


func _update_roster() -> void:
	var lines: Array[String] = []
	var rows: Array = []
	var ref := _focus_dist()
	for k in riders.size():
		var r: Dictionary = riders[k]
		if k == 0:
			continue
		var d: float = r["d_render"] if r.get("live", false) else player_dist + float(r["offset"])
		var gap := fposmod(d - ref + lap_len * 0.5, lap_len) - lap_len * 0.5
		rows.append([gap, r])
	rows.sort_custom(func(a, b): return a[0] > b[0])
	if follow_name == "":
		var ro := ("   [color=#ffbf33]%d ride-ons[/color]" % rideons_received) if rideons_received > 0 else ""
		var me := my_name if my_name == "You" else "%s (you)" % my_name
		lines.append("[color=#%s]●[/color]  %s%s" % [(riders[0]["color"] as Color).to_html(false), me, ro])
	for row in rows:
		var r: Dictionary = row[1]
		var extra := "   " + fmt_gap(float(row[0]))
		if r.get("live", false):
			extra = "   %d W   %s" % [int(r["power"]), fmt_gap(float(row[0]))]
		if r == follow_r:
			extra = "   %d W   ◀ watching" % int(r["power"])
		lines.append("[color=#%s]●[/color]  %s[color=#aab4c0]%s[/color]" % [(r["color"] as Color).to_html(false), r["name"], extra])
	roster_text.text = "\n".join(lines)
	roster_panel.size.y = 22 + 23 * lines.size()
	if live_mode and live_status != null:
		if elapsed - live_last_packet < 3.0:
			live_status.text = "● LIVE  zoffline  ·  %d riders online" % live_by_id.size()
			if follow_name != "":
				live_status.text += "  ·  watching %s" % (follow_r["name"] if not follow_r.is_empty() else "(not found)")
			live_status.add_theme_color_override("font_color", Color(0.45, 1.0, 0.5))
		else:
			live_status.text = "○ waiting for zoffline bridge…"
			live_status.add_theme_color_override("font_color", Color(1.0, 0.75, 0.4))


# -------------------------------------------------------------------------- shots ---------

func _run_shots() -> void:
	var presets := [
		["01_start_arch", lap_len - 32.0, 0],
		["02_rider_closeup", 760.0, 1],
		["03_group_front", 1500.0, 2],
		["04_scenic_high", 2300.0, 3],
		["05_chase_hills", 1180.0, 0],
		["08_overpass", 1560.0, 1],
		["06_lagoon_boardwalk", 2560.0, 0],
		["07_lagoon_from_water", 2600.0, 4],
	]
	if not osm_data.is_empty():
		var tag := world_dir.trim_suffix("/").get_file()
		if lap_len > 5000.0:
			presets = [
				[tag + "_01_chase", 60.0, 0], [tag + "_02_side", 1500.0, 1], [tag + "_03_front", 3300.0, 2],
				[tag + "_04_high", 4300.0, 3], [tag + "_05_chase", 6200.0, 0], [tag + "_06_chase", 8400.0, 0],
			]
		else:
			presets = [
			[tag + "_01_chase", 40.0, 0], [tag + "_02_side", 300.0, 1], [tag + "_03_front", 560.0, 2],
				[tag + "_04_high", 820.0, 3], [tag + "_05_chase", 1000.0, 0], [tag + "_06_chase", 1250.0, 0],
			]
	await get_tree().create_timer(2.5).timeout
	for p in presets:
		player_dist = p[1]
		cam_mode = p[2]
		cam_snap = true
		await get_tree().create_timer(1.6).timeout
		await RenderingServer.frame_post_draw
		var img := get_viewport().get_texture().get_image()
		var path: String = shots_dir.path_join(p[0] + ".png")
		img.save_png(path)
		print("saved ", path)
	get_tree().quit()
