extends Node
## The director: watches the game and gives GI one short order per step.
##
## It follows what GI's PROMPTS.md found works best:
##   - one move per order, verb first, naming the thing by its colour
##   - sent the moment the step changes (GI needs about 2 s to act on it)
##   - said again every 4 s, in a second wording, so it does not fade
##   - one target at a time, lit up, with a white marker over it

signal order_changed(text: String, step: int, total: int)
signal finished(seconds: float)
signal form_changed(form: int)

const Player = preload("res://scripts/player.gd")
const World = preload("res://scripts/world.gd")
const SAY_AGAIN := 4.0
const FALL_LIMIT := -6.0

var world: Node3D
var player: CharacterBody3D
var link: Node
var steps: Array[Dictionary] = []
var step := -1
var done := false

var _say_timer := 0.0
var _say_index := 0
var _started_ms := 0


func setup(the_world: Node3D, the_player: CharacterBody3D, the_link: Node) -> void:
	world = the_world
	player = the_player
	link = the_link
	# Each step: two wordings, what to mark, how it is checked, and where to respawn.
	steps = [
		{"say": ["Run to the yellow door", "Walk through the yellow door"],
			"target": world.arch, "height": 6.0, "check": "door", "home": Vector3(0, 0.1, 6)},
		{"say": ["Shoot the green troll", "Shoot at the big green troll"],
			"target": world.troll, "height": 4.6, "check": "troll", "home": Vector3(0, 0.1, -34)},
		{"say": ["Walk to the red broom", "Go to the red broom"],
			"target": world.broom_item, "height": 1.6, "check": "broom", "home": Vector3(0, 0.1, -58)},
	]
	for i in world.rings.size():
		var ring: Node3D = world.rings[i]
		var before: Vector3 = Vector3(0, 3, -72) if i == 0 else world.rings[i - 1].position
		steps.append({"say": ["Fly through the blue ring", "Fly to the blue ring"],
			"target": ring, "height": 4.6, "check": "ring", "ring": i, "home": before})
	steps.append({"say": ["Fly down to the purple platform", "Land on the purple platform"],
		"target": world.platform, "height": 3.0, "check": "land", "home": Vector3(3, 4, -160)})
	steps.append({"say": ["Run under the brown tables to the green potion", "Run to the green potion"],
		"target": world.potion, "height": 1.6, "check": "potion", "home": Vector3(0, 0.4, -180)})
	steps.append({"say": ["Walk into the yellow portal", "Run to the yellow portal"],
		"target": world.portal, "height": 3.6, "check": "portal", "home": Vector3(0, 0.1, -241)})


## Start the game at a step. Earlier steps are finished at once (for testing).
func start(at_step := 0) -> void:
	_started_ms = Time.get_ticks_msec()
	for i in at_step:
		_complete(steps[i], true)
	if at_step > 0:
		player.teleport(steps[at_step]["home"])
	_begin(at_step)


func _begin(n: int) -> void:
	step = n
	var s: Dictionary = steps[n]
	world.mark(s["target"], s["height"])
	if s["check"] == "ring":
		world.light_ring(s["ring"])
		player.assist_alt = world.rings[s["ring"]].position.y - 0.8
	elif s["check"] == "land":
		world.light_ring(-1)
		player.assist_alt = 1.0
	_say_index = 0
	_say()


func _say() -> void:
	var s: Dictionary = steps[step]
	var wordings: Array = s["say"]
	var text: String = wordings[_say_index % wordings.size()]
	_say_index += 1
	_say_timer = SAY_AGAIN
	link.steer(text)
	order_changed.emit(text, step + 1, steps.size())


func _is_done(s: Dictionary) -> bool:
	var at: Vector3 = player.global_position
	match s["check"]:
		"door":
			return at.z < -31.5
		"troll":
			return world.troll_hp <= 0
		"broom":
			return Vector2(at.x, at.z).distance_to(Vector2(world.broom_item.global_position.x, world.broom_item.global_position.z)) < 1.9
		"ring":
			return world.ring_hit(s["ring"], at + Vector3.UP * 0.8)
		"land":
			return world.on_platform(at)
		"potion":
			return Vector2(at.x, at.z).distance_to(Vector2(world.potion.global_position.x, world.potion.global_position.z)) < 1.2
		"portal":
			return at.distance_to(world.portal.global_position) < 3.0
	return false


## What finishing a step does to the game. quick=true skips the effects.
func _complete(s: Dictionary, quick := false) -> void:
	match s["check"]:
		"troll":
			if world.troll_hp > 0:
				world.kill_troll()
		"broom":
			world.take_broom()
			player.set_form(Player.Form.BROOM)
			form_changed.emit(player.form)
		"ring":
			world.pass_ring(s["ring"])
		"land":
			# The witch's curse: a purple flash, a short freeze, and now a cat.
			if not quick:
				world.puff(player.global_position + Vector3.UP, World.PURPLE)
				player.frozen_for = 1.2
			player.set_form(Player.Form.CAT)
			form_changed.emit(player.form)
		"potion":
			world.drink_potion()
			if not quick:
				world.puff(player.global_position + Vector3.UP * 0.5, World.GREEN)
			player.set_form(Player.Form.WIZARD)
			form_changed.emit(player.form)


func _physics_process(delta: float) -> void:
	if done or step < 0:
		return
	var s: Dictionary = steps[step]
	if player.global_position.y < FALL_LIMIT:
		player.teleport(s["home"])
	if _is_done(s):
		_complete(s)
		if step == steps.size() - 1:
			done = true
			world.mark(null)
			link.steer("Wave")
			finished.emit((Time.get_ticks_msec() - _started_ms) / 1000.0)
			return
		_begin(step + 1)
		return
	_say_timer -= delta
	if _say_timer <= 0.0:
		_say()
