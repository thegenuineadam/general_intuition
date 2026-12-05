extends OmniLight3D
## Makes a light flicker like a flame: a slow sway plus quick random jitter.

var _base := 1.0
var _phase := 0.0


func _ready() -> void:
	_base = light_energy
	_phase = randf() * 100.0


func _process(_delta: float) -> void:
	var t := Time.get_ticks_msec() / 1000.0 + _phase
	light_energy = _base * (0.88 + 0.08 * sin(t * 7.0) + 0.06 * sin(t * 17.3 + 1.3) + 0.04 * sin(t * 31.0))
