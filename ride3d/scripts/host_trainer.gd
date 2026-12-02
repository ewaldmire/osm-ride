extends RefCounted
## Trainer data from the host Android app (Oath Strong) when the ride view runs inside it:
## the app's own Bluetooth trainer and heart-rate connections feed power/cadence/heart rate,
## and we send the road grade back so a smart trainer makes climbs harder. Same fields as
## test_trainer.gd, so main.gd treats both alike.

var connected := false
var power := 0.0      # watts
var cadence := 0.0    # rpm
var heart_rate := 0   # bpm, 0 = none
var host: Object
var _grade_sent := 999.0
var _grade_t := 0.0


func _init(h: Object) -> void:
	host = h


## "Connect" in the Trainer panel: use the app's simulated trainer when none is paired.
func connect_trainer() -> void:
	host.startSimulatedTrainer()


func disconnect_trainer() -> void:
	host.stopSimulatedTrainer()


func update(dt: float, grade: float) -> void:
	var d: PackedFloat64Array = host.trainerData()   # [connected, power, cadence, heart_rate]
	connected = d.size() > 0 and d[0] > 0.5
	if d.size() >= 4:
		power = d[1]
		cadence = d[2]
		heart_rate = int(d[3])
	_grade_t += dt
	var pct := snappedf(grade * 100.0, 0.5)
	if connected and _grade_t >= 1.0 and absf(pct - _grade_sent) >= 0.5:
		_grade_t = 0.0
		_grade_sent = pct
		host.setGrade(pct)
