extends RefCounted
## A simulated smart trainer for testing without hardware: a "virtual athlete" riding
## around 200 W, pushing harder on climbs, easing on descents, with a surge every couple of
## minutes and a little pedal-stroke noise. Real Bluetooth (FTMS) trainers will feed the
## same fields (power, cadence) later.

var connected := false
var power := 0.0      # watts
var cadence := 0.0    # rpm
var _t := 0.0
var _noise := 0.0
var _rng := RandomNumberGenerator.new()


func connect_trainer() -> void:
	connected = true
	_t = 0.0
	_rng.randomize()


func disconnect_trainer() -> void:
	connected = false
	power = 0.0
	cadence = 0.0


func update(dt: float, grade: float) -> void:
	if not connected:
		return
	_t += dt
	_noise = lerpf(_noise, _rng.randf_range(-14.0, 14.0), clampf(dt * 2.0, 0.0, 1.0))
	var target := 200.0 + 22.0 * sin(_t * 0.05) + clampf(grade * 1800.0, -80.0, 110.0)
	var surging := fmod(_t, 120.0) > 105.0
	if surging:
		target += 150.0
	if target < 60.0:
		target = 60.0
	power = lerpf(power, target + _noise, clampf(dt * 1.8, 0.0, 1.0))
	var cad_target := 86.0 + 5.0 * sin(_t * 0.09) + (10.0 if surging else 0.0) + clampf(-grade * 120.0, -8.0, 6.0)
	cadence = lerpf(cadence, cad_target, clampf(dt * 1.2, 0.0, 1.0))
