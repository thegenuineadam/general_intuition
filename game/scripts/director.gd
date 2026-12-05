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
	var ring_points: Array = World.RING_POINTS
	steps = [
		{"say": ["Run to the yellow door", "Walk through the yellow door"],
			"target": world.arch, "height": 6.0, "check": "door", "home": Vector3(0, 0.1, 6),
			"path": [Vector3(0, 0, 5), Vector3(0, 0, -6), Vector3(2, 0, -12), Vector3(5, 0, -14), Vector3(9, 0, -14)]},
		{"say": ["Shoot the green troll", "Shoot at the big green troll"],
			"target": world.troll, "height": 9.0, "check": "troll", "home": Vector3(28, 3.1, -14), "big_arrow": true,
			"path": [Vector3(12, 0.4, -14), Vector3(26, 3, -14), Vector3(33, 3, -14)]},
		{"say": ["Walk to the red broom", "Go to the red broom"],
			"target": world.broom_item, "height": 1.6, "check": "broom", "home": Vector3(36, 3.1, -9),
			"path": [Vector3(36, 3, -12), Vector3(38, 3, -8), Vector3(38, 3, -3.5), Vector3(38, 0, 12), Vector3(38, 0, 21)]},
	]
	for i in world.rings.size():
		var ring: Node3D = world.rings[i]
		var before: Vector3 = Vector3(36, 2, 28) if i == 0 else ring_points[i - 1]
		steps.append({"say": ["Fly through the blue ring", "Fly to the blue ring"],
			"target": ring, "height": 4.6, "check": "ring", "ring": i, "home": before,
			"crumbs": [before, ring.position]})
	steps.append({"say": ["Fly down to the purple platform", "Land on the purple platform"],
		"target": world.platform, "height": 3.0, "check": "land", "home": ring_points[ring_points.size() - 1],
		"crumbs": [ring_points[ring_points.size() - 1], Vector3(156, 1, 22)]})
	steps.append({"say": ["Run through the brown door", "Go to the brown door"],
		"target": world.hall_door, "height": 6.0, "check": "hall", "home": Vector3(152, 0.4, 22),
		"path": [Vector3(152, 0.3, 22), Vector3(161, 0.3, 22), Vector3(168, 0, 22)]})
	steps.append({"say": ["Climb up to the hole in the wall", "Climb the brown wall"],
		"target": world.hole, "height": 1.9, "check": "hole", "home": Vector3(173.5, 0.1, 22), "wall_arrows": true,
		"path": [Vector3(173, 0, 22), Vector3(180, 0, 22), Vector3(187.5, 0, 22)]})
	steps.append({"say": ["Jump over the gap to the blue lantern", "Run and jump to the blue lantern"],
		"target": world.lantern_gap, "height": 3.0, "check": "lantern", "color": World.BLUE, "home": Vector3(197, 0.1, 22),
		"path": [Vector3(196, 0, 22), Vector3(203, 0, 22), Vector3(212, 0, 22), Vector3(214, 0, 22)]})
	steps.append({"say": ["Run up to the green potion", "Climb up to the green potion"],
		"target": world.potion, "height": 1.6, "check": "potion", "home": Vector3(212, 0.1, 22),
		"path": [Vector3(213, 0, 22), Vector3(219, 0, 22), Vector3(221.5, 0, 22)]})
	steps.append({"say": ["Walk up the ramp to the red lantern", "Go to the red lantern"],
		"target": world.lantern_top, "height": 3.0, "check": "lantern", "color": World.RED, "home": Vector3(227.5, 5.6, 22),
		"path": [Vector3(228, 5.5, 23), Vector3(229, 5.5, 26.8), Vector3(234, 8.5, 26.8), Vector3(236, 8.5, 26.8)]})
	steps.append({"say": ["Walk into the yellow portal", "Run to the yellow portal"],
		"target": world.portal, "height": 3.6, "check": "portal", "home": Vector3(236, 8.6, 26.8),
		"path": [Vector3(236, 8.5, 26.4), Vector3(237.3, 8.5, 25.4)]})


## Start the game at a step. Earlier steps are finished at once (for testing).
## Route help: when GI makes no progress toward its target for STUCK_SECONDS,
## turn the hero (only the facing) toward the next floor arrow, then let GI
## carry on. GI still does all the moving, jumping and shooting.
const STUCK_SECONDS := 4.0
const TURN_SPEED := 2.0          # radians a second while helping
var assisting := false
var _best := INF
var _stuck_for := 0.0


func _route_aim(s: Dictionary) -> Vector3:
	var at: Vector3 = player.global_position
	if s.has("path"):
		var points: Array = s["path"]
		var nearest := 0
		for i in points.size():
			if at.distance_to(points[i]) < at.distance_to(points[nearest]):
				nearest = i
		var next: int = mini(nearest + 1, points.size() - 1)
		if at.distance_to(points[next]) > 2.0:
			return points[next]
	return s["target"].global_position if is_instance_valid(s["target"]) else at


func _route_help(s: Dictionary, delta: float) -> void:
	var aim := _route_aim(s)
	var d: float = player.global_position.distance_to(aim)
	if is_instance_valid(s["target"]):
		d = player.global_position.distance_to(s["target"].global_position)
	if d < _best - 1.0:
		_best = d
		_stuck_for = 0.0
		assisting = false
		return
	_stuck_for += delta
	if _stuck_for < STUCK_SECONDS:
		return
	assisting = true
	var to := aim - player.global_position
	to.y = 0.0
	if to.length() < 0.5:
		return
	var want := atan2(-to.x, -to.z)
	var diff := wrapf(want - player.rotation.y, -PI, PI)
	player.rotation.y += clampf(diff, -TURN_SPEED * delta, TURN_SPEED * delta)
	if absf(diff) < 0.15:
		# Facing the way now: give GI a fresh few seconds before helping again.
		_stuck_for = 0.0
		_best = d
		assisting = false


func start(at_step := 0) -> void:
	_started_ms = Time.get_ticks_msec()
	link.reset()   # forget the intro: start fresh on the first order
	for i in at_step:
		_complete(steps[i], true)
	if at_step > 0:
		_go_home(steps[at_step])
	_begin(at_step)


## Put the hero at a step's home spot, turned toward the target.
func _go_home(s: Dictionary) -> void:
	var home: Vector3 = s["home"]
	player.teleport(home)
	var to: Vector3 = s["target"].global_position - home if is_instance_valid(s["target"]) else Vector3(0, 0, -1)
	if s["check"] == "door":
		to = Vector3(0, 0, -1)
	if Vector2(to.x, to.z).length() > 0.5:
		player.rotation.y = atan2(-to.x, -to.z)


func _begin(n: int) -> void:
	_best = INF
	_stuck_for = 0.0
	assisting = false
	step = n
	var s: Dictionary = steps[n]
	world.mark(s["target"], s["height"])
	world.show_troll_arrow(s.get("big_arrow", false))
	world.show_wall_arrows(s.get("wall_arrows", false))
	world.light_lantern(s["target"] if s["check"] == "lantern" else null, s.get("color", World.BLUE))
	if s.has("path"):
		world.show_path(s["path"])
	elif s.has("crumbs"):
		world.show_crumbs(s["crumbs"][0], s["crumbs"][1])
	else:
		world.clear_guides()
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
			return at.x > 12.5 and absf(at.z + 14.0) < 6.0
		"troll":
			return world.troll_hp <= 0
		"broom":
			return Vector2(at.x, at.z).distance_to(Vector2(world.broom_item.global_position.x, world.broom_item.global_position.z)) < 1.9
		"ring":
			return world.ring_hit(s["ring"], at + Vector3.UP * 0.8)
		"land":
			return world.on_platform(at)
		"hall":
			return world.in_hall(at)
		"hole":
			return world.through_hole(at) and at.y < 2.2
		"lantern":
			return world.at_lantern(at, s["target"])
		"potion":
			return world.at_potion(at)
		"portal":
			return at.distance_to(world.portal.global_position) < 3.6
	return false


## What finishing a step does to the game. quick=true skips the effects.
func _complete(s: Dictionary, quick := false) -> void:
	match s["check"]:
		"door":
			world.close_gate("door", quick)    # a plain stone block drops behind the hero
			world.hide_yellow_door()
		"troll":
			if world.troll_hp > 0:
				world.kill_troll()
			if quick:
				world.open_gate("exit", true)
		"broom":
			world.take_broom()
			world.close_gate("exit", quick)    # no way back up the ramp
			player.set_form(Player.Form.BROOM)
			form_changed.emit(player.form)
			if not quick:
				link.reset()   # a new body: let GI start fresh
		"ring":
			world.pass_ring(s["ring"])
		"land":
			# The witch's curse: a purple flash, a short freeze, and now a cat.
			if not quick:
				world.puff(player.global_position + Vector3.UP, World.PURPLE)
				player.frozen_for = 1.2
			player.set_form(Player.Form.CAT)
			form_changed.emit(player.form)
			if not quick:
				link.reset()   # a new body: let GI start fresh
		"hall":
			world.close_gate("hall", quick)
			world.hide_brown_door()
		"potion":
			world.drink_potion()
			world.seal_ledge(quick)
			if not quick:
				world.puff(player.global_position + Vector3.UP * 0.5, World.GREEN)
			player.set_form(Player.Form.WIZARD)
			form_changed.emit(player.form)
			if not quick:
				link.reset()   # a new body: let GI start fresh


func _physics_process(delta: float) -> void:
	if done or step < 0:
		return
	var s: Dictionary = steps[step]
	if player.global_position.y < FALL_LIMIT:
		_go_home(s)
	_route_help(s, delta)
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
