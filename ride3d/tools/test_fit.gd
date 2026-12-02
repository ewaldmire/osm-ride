extends SceneTree
## godot --headless --path . -s tools/test_fit.gd -- <out.fit> : writes a 10-minute sample ride.

func _init() -> void:
	var FitWriter = load("res://scripts/fit_writer.gd")
	if FitWriter == null or not FitWriter.can_instantiate():
		quit(1)
		return
	var out: String = OS.get_cmdline_user_args()[0]
	var t0 := 1796000000.0
	var samples := []
	var d := 0.0
	for i in 600:
		var spd := 9.0 + sin(i * 0.05)
		d += spd
		samples.append({"t": t0 + i, "dist": d, "speed": spd, "power": 200 + 30 * sin(i * 0.1), "cadence": 88, "alt": 10 + 5 * sin(i * 0.01),
			"lat": 40.78 + i * 0.00005, "lon": -73.96 - i * 0.00003, "hr": 140 + i % 10})
	var summary := {"start": t0, "end": t0 + 600, "moving_s": 600, "dist": d, "avg_speed": d / 600.0, "max_speed": 10.0,
		"avg_power": 200, "max_power": 230, "avg_cadence": 88, "ascent": 12}
	var bytes: PackedByteArray = FitWriter.new().build(samples, summary)
	var f := FileAccess.open(out, FileAccess.WRITE)
	f.store_buffer(bytes)
	f.close()
	print("wrote %d bytes" % bytes.size())
	quit()
