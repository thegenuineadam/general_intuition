extends CharacterBody3D
## The hero. Five forms, each moving its own way:
##   WIZARD - (shown as the WITCH) runs on the ground, jumps, casts a spell with the left click
##   BROOM  - the witch flies: W/S forward and back, A/D sideways, Space up, Shift down
##   CAT    - small and quick, fits under the tables, cannot cast. Cat abilities:
##              * WALL CLIMB: hold W while pushing into a wall that is in the group
##                "climbable". The cat climbs at 4 m/s with gravity off and its body
##                tilted up the wall. At the top it hops forward onto the ledge.
##                Let go of W and it slides down slowly. A/D shuffle sideways, and a
##                fresh Space press on the wall jumps off it. `climbing` is true
##                while the cat is stuck to a wall.
##              * DOUBLE JUMP: press Space again in the air (a fresh press), or just
##                keep Space held: the second jump fires about 0.3 s after the first.
##              * CROUCH / SNEAK: hold Shift. A smaller body (fits lower gaps), slower.
##                The cat stays crouched while something is low above its head.
##              * POUNCE: crouch (Shift) while moving and press Space. A long, low leap.
##   FROG   - slow, but jumps very high (a curse in the duel)
##   SHEEP  - slow and woolly (a curse in the duel)
## The mouse turns the hero left and right, and tilts the camera a little.
## Keys mean screen directions (no tank controls): GI's PROMPTS.md found
## that works far better.
##
## All models are built from spheres, capsules, cylinders, tori and boxes with the
## soft vinyl look, and are animated in code (walk cycle, breathing, squash and
## stretch, cast pose, swaying hair, cape and tail). Each model keeps its moving
## parts in a small dictionary (its "rig"), stored on the model as meta "rig".

signal cast_spell(origin: Vector3, direction: Vector3, caster: Node3D)

const Look = preload("res://scripts/look.gd")
const SHADOW_SHADER := preload("res://shaders/contact_shadow.gdshader")
const HeroRig = preload("res://scripts/hero_rig.gd")
const CHARACTER := preload("res://models/character.glb")
const CHARACTER_SCALE := 0.95     # the model is 2.04 m with its hat
const BROOM_MODEL := preload("res://models/broom.glb")
const BROOM_SCALE := 2.5          # the model is 1.13 m from bristles to tip
const BROOM_AXIS := Vector3(0.5676, 0.8233, 0.0032)   # bristles to tip, in the model
const BROOM_SEAT := Vector3(-0.062, -0.145, -0.001) + BROOM_AXIS * 0.2   # in the model, just ahead of the binding

enum Form { WIZARD, BROOM, CAT, FROG, SHEEP }
const FORM_NAMES := ["WITCH", "BROOM", "CAT", "FROG", "SHEEP"]
const ANIMALS := [Form.CAT, Form.FROG, Form.SHEEP]

const GRAVITY := 24.0
const TURN_PER_PIXEL := 0.0025
const TILT_PER_PIXEL := 0.0015

# One value per form, in the order WIZARD, BROOM, CAT, FROG, SHEEP.
const RADIUS := [0.4, 0.5, 0.25, 0.3, 0.4]
const HEIGHT := [1.8, 1.4, 0.5, 0.6, 0.9]
const EYE := [2.7, 2.7, 0.7, 1.0, 1.5]   # the point the camera looks at, above the head, so the hero sits low on screen and never hides the target
const ARM := [4.5, 6.0, 2.8, 3.0, 3.5]   # how far behind the camera sits
const SPEED := [7.5, 15.0, 9.5, 5.0, 6.0]
const JUMP := [8.5, 0.0, 7.5, 12.0, 6.0]

# Cat extras.
const CLIMB_SPEED := 4.0
const SLIDE_SPEED := 1.5
const CROUCH_RADIUS := 0.18
const CROUCH_HEIGHT := 0.36
const CAST_TIME := 0.4

const NAVY := Color(0.12, 0.12, 0.2)
const SKIN := Color(0.95, 0.8, 0.68)
const HAIR := Color(0.14, 0.08, 0.06)       # dark brown, never red
const SILVER := Color(0.55, 0.58, 0.64)     # buckle and clasps: silver, not yellow
const LEATHER := Color(0.2, 0.15, 0.12)
const WOOD := Color(0.4, 0.26, 0.14)
const STRAW := Color(0.26, 0.17, 0.1)       # dark twigs: a pale tail read as "yellow" to GI
const FUR := Color(0.13, 0.13, 0.15)
const FROG_SKIN := Color(0.42, 0.4, 0.22)   # dull olive: GI may be told to find a GREEN potion
const FROG_BELLY := Color(0.6, 0.57, 0.4)
const WOOL := Color(0.95, 0.94, 0.9)
const SPARK := Color(0.82, 0.88, 1.0)       # broom trail: pale silver-blue, not a target colour

var robe_color := NAVY         # set before adding the hero to the scene
var own_camera := true         # false when another viewport films this hero
var form: int = Form.WIZARD
var is_down: Callable          # set by main: asks "is this key held?" by GI key name
var assist_alt := NAN          # broom only: the height the flight assist drifts to
var frozen_for := 0.0          # seconds the hero cannot move (during the curse)
var climbing := false          # cat only: true while stuck to a climbable wall
var camera: Camera3D

var _pitch := -0.3
var _cooldown := 0.0
var _shape: CollisionShape3D
var _pivot: Node3D
var _arm: SpringArm3D
var _models: Array[Node3D] = []
var _bob := 0.0
var _blob: MeshInstance3D

# Cat state.
var _crouching := false
var _jumps_left := 0
var _air_time := 0.0
var _space_prev := false
var _pounce_cooldown := 0.0
var _climb_dir := Vector3.ZERO     # the direction facing into the wall being climbed
var _wall_normal := Vector3.ZERO

# Animation state.
var _t := 0.0                      # clock for idle motion
var _phase := 0.0                  # walk-cycle phase, advances with speed
var _speed := 0.0                  # smoothed ground speed
var _cast_t := 0.0                 # counts down while the cast pose shows
var _stretch := 0.0                # squash (<0) and stretch (>0) of the body
var _crouch_k := 0.0               # 0 standing, 1 crouched (smooth)
var _was_floor := true
var _vy_before := 0.0              # vertical speed just before the last move


func _ready() -> void:
	_shape = CollisionShape3D.new()
	add_child(_shape)
	_pivot = Node3D.new()
	add_child(_pivot)
	_arm = SpringArm3D.new()
	var probe := SphereShape3D.new()
	probe.radius = 0.25
	_arm.shape = probe
	_arm.add_excluded_object(get_rid())
	_pivot.add_child(_arm)
	camera = Camera3D.new()
	camera.fov = 72
	camera.current = own_camera
	_arm.add_child(camera)
	# The story hero is the skinned character; duels and co-op keep the procedural
	# witch, whose robe takes the team colour that GI is told to look for.
	var skinned := robe_color == NAVY
	_models = [_make_character(false) if skinned else _make_witch(false),
		_make_character(true) if skinned else _make_witch(true),
		_make_cat(), _make_frog(), _make_sheep()]
	for model in _models:
		add_child(model)
	# A soft shadow blob under the feet, so the hero looks planted on the ground.
	_blob = MeshInstance3D.new()
	var blob := _blob
	var quad := QuadMesh.new()
	quad.size = Vector2(1.6, 1.6)
	blob.mesh = quad
	blob.rotation_degrees.x = -90
	blob.position.y = 0.03
	var shadow := ShaderMaterial.new()
	shadow.shader = SHADOW_SHADER
	blob.material_override = shadow
	blob.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(blob)
	set_form(Form.WIZARD)


func is_animal() -> bool:
	return form in ANIMALS


## Switch body: changes the collision shape, the camera and the model.
func set_form(new_form: int) -> void:
	form = new_form
	_crouching = false
	_crouch_k = 0.0
	climbing = false
	_apply_shape()
	_pivot.position.y = EYE[form]
	_arm.spring_length = ARM[form]
	for i in _models.size():
		_models[i].visible = i == form
		_models[i].rotation = Vector3.ZERO
		_models[i].scale = Vector3.ONE
		_models[i].position = Vector3.ZERO
	_blob.visible = form != Form.BROOM
	if form == Form.BROOM:
		position.y += 0.6
	else:
		assist_alt = NAN
	velocity = Vector3.ZERO


## Make the collision capsule match the form (the cat is smaller while crouched).
func _apply_shape() -> void:
	var capsule := CapsuleShape3D.new()
	capsule.radius = RADIUS[form]
	capsule.height = HEIGHT[form]
	if form == Form.CAT and _crouching:
		capsule.radius = CROUCH_RADIUS
		capsule.height = CROUCH_HEIGHT
	_shape.shape = capsule
	_shape.position.y = capsule.height / 2.0


## Mouse movement: turn left/right, tilt the camera up/down a little.
func look(dx: float, dy: float) -> void:
	rotation.y -= dx * TURN_PER_PIXEL
	_pitch = clampf(_pitch - dy * TILT_PER_PIXEL, -0.75, -0.08)
	_pivot.rotation.x = _pitch


## Left click: fire a spell straight ahead (witch form only).
func cast() -> void:
	if form != Form.WIZARD or _cooldown > 0.0 or frozen_for > 0.0:
		return
	_cooldown = 0.35
	_cast_t = CAST_TIME
	var ahead := -global_transform.basis.z
	cast_spell.emit(spell_origin(), ahead, self)


## Where a spell leaves the wand. The crosshair is drawn where the spell's
## straight path is 15 m ahead (see aim_point).
func spell_origin() -> Vector3:
	return global_position + Vector3.UP * 1.3 - global_transform.basis.z * 0.7


## A point on the spell's path, 15 m ahead: main.gd puts the crosshair over it.
func aim_point(distance := 15.0) -> Vector3:
	return spell_origin() - global_transform.basis.z * distance


## Move to a spot and stop, for respawns and for jumping to a step.
func teleport(spot: Vector3) -> void:
	global_position = spot
	velocity = Vector3.ZERO


func _held(key_name: String) -> bool:
	return is_down.is_valid() and is_down.call(key_name)


func _axis(plus_a: String, plus_b: String, minus_a: String, minus_b: String) -> float:
	return float(_held(plus_a) or _held(plus_b)) - float(_held(minus_a) or _held(minus_b))


func _physics_process(delta: float) -> void:
	_cooldown = maxf(_cooldown - delta, 0.0)
	_pounce_cooldown = maxf(_pounce_cooldown - delta, 0.0)
	_cast_t = maxf(_cast_t - delta, 0.0)
	_move(delta)
	_animate(delta)


## Everything about moving: keys in, velocity out.
func _move(delta: float) -> void:
	var before := global_position
	_move_inner(delta)
	_keep_out_of_walls(before)


## Safety net against slipping through a wall: look along the line the hero
## just travelled; if it crosses a solid wall, put the hero back where it was.
func _keep_out_of_walls(before: Vector3) -> void:
	var after := global_position
	if before.distance_to(after) < 0.05:
		return
	var lift := Vector3.UP * minf(0.3, HEIGHT[form] * 0.5)
	var query := PhysicsRayQueryParameters3D.create(before + lift, after + lift)
	query.exclude = [get_rid()]
	var hit := get_world_3d().direct_space_state.intersect_ray(query)
	if hit.is_empty():
		return
	var normal: Vector3 = hit["normal"]
	if absf(normal.y) > 0.7:
		return   # a floor or ceiling: ordinary landing, not a wall
	global_position = before
	velocity = Vector3(0.0, minf(velocity.y, 0.0), 0.0)


## The real movement code (see _move).
func _move_inner(delta: float) -> void:
	if frozen_for > 0.0:
		frozen_for -= delta
		velocity.x = move_toward(velocity.x, 0.0, 30.0 * delta)
		velocity.z = move_toward(velocity.z, 0.0, 30.0 * delta)
		velocity.y = 0.0 if form == Form.BROOM else velocity.y - GRAVITY * delta
		climbing = false
		move_and_slide()
		return

	var forward := _axis("KeyW", "ArrowUp", "KeyS", "ArrowDown")
	var sideways := _axis("KeyD", "ArrowRight", "KeyA", "ArrowLeft")
	var wish := -global_transform.basis.z * forward + global_transform.basis.x * sideways
	wish.y = 0.0
	if wish.length() > 1.0:
		wish = wish.normalized()

	if form == Form.BROOM:
		var down := _held("ShiftLeft") or _held("ShiftRight") or _held("ControlLeft")
		var up := float(_held("Space")) - float(down)
		var target: Vector3 = wish * SPEED[form]
		if up != 0.0:
			target.y = up * 7.0
		elif not is_nan(assist_alt):
			# Flight assist: with no up/down key held, drift toward the ring's height.
			target.y = clampf((assist_alt - global_position.y) * 1.5, -4.0, 4.0)
		velocity = velocity.lerp(target, clampf(3.0 * delta, 0.0, 1.0))
		velocity = velocity.limit_length(SPEED[form] + 1.0)   # never faster than the broom's top speed
		# Lean into the turn and the climb, so the flying reads on screen.
		_models[form].rotation.x = lerpf(_models[form].rotation.x, -velocity.y * 0.04, 0.1)
		_models[form].rotation.z = lerpf(_models[form].rotation.z, -sideways * 0.25, 0.1)
		move_and_slide()
		return

	_move_ground(delta, forward, sideways, wish)


## Walking forms: witch, cat, frog and sheep (the cat has extra moves).
func _move_ground(delta: float, forward: float, sideways: float, wish: Vector3) -> void:
	var space := _held("Space")
	var pressed := space and not _space_prev      # a fresh press, not a held key
	_space_prev = space
	var is_cat := form == Form.CAT
	var speed: float = SPEED[form]

	if is_cat:
		_set_crouch(_held("ShiftLeft") or _held("ShiftRight"))
		if _crouching:
			speed *= 0.55
		if _climb(delta, forward, sideways, pressed):
			_vy_before = velocity.y
			move_and_slide()
			return

	var target: Vector3 = wish * speed
	var grip := 10.0 if is_on_floor() else 3.0
	velocity.x = lerpf(velocity.x, target.x, clampf(grip * delta, 0.0, 1.0))
	velocity.z = lerpf(velocity.z, target.z, clampf(grip * delta, 0.0, 1.0))
	velocity.y -= GRAVITY * delta

	if is_on_floor():
		_air_time = 0.0
		_jumps_left = 1 if is_cat else 0
		if is_cat and _crouching and space and wish.length() > 0.1 and _pounce_cooldown <= 0.0:
			# Pounce: a long, low leap.
			var leap := wish.normalized()
			velocity.x = leap.x * 12.0
			velocity.z = leap.z * 12.0
			velocity.y = 4.5
			_pounce_cooldown = 0.9
			_stretch = 0.2
		elif space and not (is_cat and _crouching):
			velocity.y = JUMP[form]
	else:
		_air_time += delta
		# Double jump: a fresh press, or Space still held 0.3 s into the jump.
		if is_cat and _jumps_left > 0 and (pressed or (space and _air_time > 0.3)):
			_jumps_left = 0
			velocity.y = JUMP[form] * 0.9
			_stretch = 0.2
			Look.burst(get_parent(), global_position + Vector3.UP * 0.2, Color(0.85, 0.88, 0.95))
	# A small bob while moving.
	if wish.length() > 0.1 and is_on_floor():
		_bob += delta * (14.0 if is_cat else 10.0)
	_vy_before = velocity.y
	move_and_slide()


## Cat wall climbing. Returns true when the cat is stuck to a wall this frame
## (then the normal walking code is skipped).
func _climb(delta: float, forward: float, sideways: float, pressed: bool) -> bool:
	var on_wall := _touching_climbable()
	var attached := on_wall and (forward > 0.0 or (climbing and not is_on_floor()))
	if climbing and not on_wall:
		# The wall ran out: we are over the top, so hop forward onto the ledge.
		climbing = false
		if forward > 0.0 and velocity.y > 0.0:
			velocity = _climb_dir * 6.0
			velocity.y = 3.5
		return false
	if not attached:
		climbing = false
		return false
	climbing = true
	_climb_dir = -_wall_normal
	_jumps_left = 1
	_air_time = 0.0
	if pressed:
		# Jump off the wall.
		climbing = false
		velocity = _wall_normal * 6.0
		velocity.y = JUMP[form]
		return false
	var right := _climb_dir.cross(Vector3.UP).normalized()
	var along := right * sideways * 3.0
	var push := _climb_dir * 2.0             # keep pressing into the wall
	velocity.x = push.x + along.x
	velocity.z = push.z + along.z
	velocity.y = CLIMB_SPEED if forward > 0.0 else -SLIDE_SPEED
	_bob += delta * 14.0
	return true


## Is the last move touching a wall that belongs to the group "climbable"?
func _touching_climbable() -> bool:
	if not is_on_wall():
		return false
	for i in get_slide_collision_count():
		var hit := get_slide_collision(i)
		var body := hit.get_collider()
		if body is Node and body.is_in_group("climbable") and absf(hit.get_normal().y) < 0.4:
			_wall_normal = Vector3(hit.get_normal().x, 0.0, hit.get_normal().z).normalized()
			return true
	return false


## Cat crouch: swap to the small body, and only stand up when there is room.
func _set_crouch(want: bool) -> void:
	if want == _crouching:
		return
	if not want and test_move(global_transform, Vector3.UP * (HEIGHT[form] - CROUCH_HEIGHT + 0.02)):
		return   # something low is above: stay small
	_crouching = want
	_apply_shape()


# ------------------------------------------------------------- animation ----

## Move the parts of the current model: walk cycle, breathing, squash and
## stretch, cast pose, swaying hair, cape and tail.
func _animate(delta: float) -> void:
	_t += delta
	var flat := Vector2(velocity.x, velocity.z).length()
	_speed = lerpf(_speed, flat, clampf(10.0 * delta, 0.0, 1.0))
	var model := _models[form]
	var rig: Dictionary = model.get_meta("rig")
	var run := clampf(_speed / SPEED[form], 0.0, 1.0)
	if form == Form.BROOM:
		run = clampf(_speed / 8.0, 0.0, 1.0)
	_phase += delta * (3.0 + _speed * 1.1)
	var swing := sin(_phase) * run

	# Squash on landing, stretch while rising or falling.
	var floor_now := is_on_floor()
	if floor_now and not _was_floor and _vy_before < -5.0:
		_stretch = -0.22
	_was_floor = floor_now
	var stretch_target := 0.0 if floor_now else clampf(velocity.y * 0.02, -0.12, 0.2)
	_stretch = lerpf(_stretch, stretch_target, clampf(12.0 * delta, 0.0, 1.0))
	_crouch_k = lerpf(_crouch_k, 1.0 if _crouching else 0.0, clampf(14.0 * delta, 0.0, 1.0))
	if form != Form.BROOM:
		var s := _stretch
		model.scale = Vector3(1.0 - s * 0.5, (1.0 + s) * (1.0 - 0.3 * _crouch_k), 1.0 - s * 0.5)

	if rig.has("hero"):
		_animate_character(rig, run)
		return
	match form:
		Form.WIZARD:
			_animate_witch(rig, run, swing, false)
		Form.BROOM:
			_animate_witch(rig, run, swing, true)
		Form.CAT:
			_animate_cat(model, rig, run, delta)
		Form.FROG:
			_animate_frog(model, rig, run)
		Form.SHEEP:
			_animate_sheep(model, rig, run, swing)


func _animate_witch(rig: Dictionary, run: float, swing: float, seated: bool) -> void:
	var breathe := sin(_t * 2.2)
	rig["torso"].scale.y = 1.0 + breathe * 0.015
	rig["head"].rotation.x = breathe * 0.012 + run * 0.05
	rig["hat"].rotation.z = sin(_t * 1.7) * 0.02 - run * 0.03
	rig["hat_tip"].rotation.x = 0.4 + run * 0.35 + sin(_t * 3.0) * 0.04
	rig["tip"].scale = Vector3.ONE * (1.0 + sin(_t * 8.0) * 0.18 + (0.6 if _cast_t > 0.0 else 0.0))
	var cast_k := 0.0
	if _cast_t > 0.0:
		var u := 1.0 - _cast_t / CAST_TIME        # 0 to 1 over the cast
		cast_k = sin(minf(u * 2.0, 1.0) * PI * 0.5) * (1.0 - maxf(u - 0.6, 0.0) * 2.5)
	if seated:
		var fly := clampf(_speed / 12.0, 0.0, 1.0)
		rig["cape"].rotation.x = -0.25 - fly * 0.9 + sin(_t * 9.0) * 0.05 * fly
		rig["hair"].rotation.x = -0.15 - fly * 0.8 + sin(_t * 7.0) * 0.06 * fly
		rig["skirt"].rotation.x = -fly * 0.12
		rig["skirt"].rotation.z = sin(_t * 2.0) * 0.03
		rig["boot_l"].position.z = -0.05 + sin(_t * 3.0) * 0.05
		rig["boot_r"].position.z = 0.05 + sin(_t * 3.0 + 1.0) * 0.05
		rig["arm_l"].rotation.x = 0.8
		rig["arm_r"].rotation.x = lerpf(0.8, 1.5, cast_k)
		rig["sparks"].emitting = visible and fly > 0.1
		return
	# Walk cycle: boots step, skirt swings, cape and hair stream back.
	rig["boot_l"].position = Vector3(-0.13, 0.08 + maxf(swing, 0.0) * 0.12, -swing * 0.25)
	rig["boot_r"].position = Vector3(0.13, 0.08 + maxf(-swing, 0.0) * 0.12, swing * 0.25)
	rig["skirt"].rotation.z = sin(_phase) * 0.06 * run
	rig["skirt"].rotation.x = -run * 0.08 + sin(_phase * 2.0) * 0.02 * run
	rig["cape"].rotation.x = -0.05 - run * 0.5 + sin(_phase * 2.0) * 0.06 * run + sin(_t * 2.5) * 0.02
	if not is_on_floor():
		rig["cape"].rotation.x -= clampf(velocity.y * -0.03, -0.1, 0.5)
	rig["hair"].rotation.x = -run * 0.3 + sin(_phase * 2.0 - 0.8) * 0.08 * run + sin(_t * 2.1) * 0.02
	rig["hair"].rotation.z = sin(_phase) * 0.06 * run
	rig["arm_l"].rotation.x = -swing * 0.7
	var rest := 0.35 + swing * 0.15
	rig["arm_r"].rotation.x = lerpf(rest, 1.5, cast_k)
	rig["torso"].position.y = 0.9 + absf(sin(_phase)) * 0.03 * run


## The skinned character (story mode): its bones are posed by HeroRig.
func _animate_character(rig: Dictionary, run: float) -> void:
	var cast_k := 0.0
	if _cast_t > 0.0:
		var u := 1.0 - _cast_t / CAST_TIME        # 0 to 1 over the cast
		cast_k = sin(minf(u * 2.0, 1.0) * PI * 0.5) * (1.0 - maxf(u - 0.6, 0.0) * 2.5)
	rig["tip"].scale = Vector3.ONE * (1.0 + sin(_t * 8.0) * 0.18 + (0.6 if _cast_t > 0.0 else 0.0))
	var seated: bool = form == Form.BROOM
	var fly := clampf(_speed / 12.0, 0.0, 1.0)
	var air := 0.0 if is_on_floor() or seated else 1.0
	rig["air"] = lerpf(rig.get("air", 0.0), air, 0.2)
	rig["hero"].pose(_phase, run, _t, cast_k, rig["air"], seated, fly)
	if seated:
		rig["sparks"].emitting = visible and fly > 0.1


func _animate_cat(model: Node3D, rig: Dictionary, run: float, delta: float) -> void:
	var gait := run
	if climbing:
		gait = 1.0 if velocity.y > 0.0 else 0.2
		_phase += delta * 8.0
	var swing := sin(_phase) * gait
	rig["leg_fl"].rotation.x = swing * 0.8
	rig["leg_br"].rotation.x = swing * 0.8
	rig["leg_fr"].rotation.x = -swing * 0.8
	rig["leg_bl"].rotation.x = -swing * 0.8
	rig["tail1"].rotation.y = sin(_t * 2.0) * 0.35
	rig["tail2"].rotation.y = sin(_t * 2.0 - 1.0) * 0.45
	rig["tail1"].rotation.x = 0.9 - run * 0.5 - _crouch_k * 0.4
	rig["head"].rotation.x = sin(_t * 1.8) * 0.02 - _crouch_k * 0.15
	rig["head"].position.y = 0.4 - _crouch_k * 0.05
	rig["body"].scale.y = 1.0 + sin(_t * 2.6) * 0.02
	var tilt := 1.3 if climbing else 0.0
	model.rotation.x = lerpf(model.rotation.x, tilt, clampf(12.0 * delta, 0.0, 1.0))
	model.position.y = lerpf(model.position.y, 0.15 if climbing else absf(sin(_bob)) * 0.05, clampf(12.0 * delta, 0.0, 1.0))


func _animate_frog(model: Node3D, rig: Dictionary, run: float) -> void:
	# Hops while it moves: up and forward, legs fold in the air.
	var hop := maxf(sin(_phase * 0.8), 0.0) * run
	model.position.y = hop * 0.22
	rig["leg_l"].rotation.x = -hop * 0.6
	rig["leg_r"].rotation.x = -hop * 0.6
	rig["throat"].scale = Vector3.ONE * (1.0 + sin(_t * 3.0) * 0.08)
	rig["eyes"].scale.y = 1.0 - maxf(sin(_t * 0.9 + 1.0) - 0.97, 0.0) * 25.0   # a blink


func _animate_sheep(model: Node3D, rig: Dictionary, run: float, swing: float) -> void:
	rig["leg_fl"].rotation.x = swing * 0.7
	rig["leg_br"].rotation.x = swing * 0.7
	rig["leg_fr"].rotation.x = -swing * 0.7
	rig["leg_bl"].rotation.x = -swing * 0.7
	model.position.y = absf(sin(_phase)) * 0.05 * run
	model.rotation.z = sin(_phase) * 0.04 * run
	rig["head"].rotation.x = sin(_phase * 2.0) * 0.06 * run + sin(_t * 1.5) * 0.03
	rig["ear_l"].rotation.z = 0.9 + sin(_phase * 2.0 + 1.0) * 0.2 * run
	rig["ear_r"].rotation.z = -0.9 - sin(_phase * 2.0 + 1.0) * 0.2 * run
	rig["wool"].scale.y = 1.0 + sin(_t * 2.0) * 0.015


# ---------------------------------------------------------------- models ----

## One coloured primitive, placed and rotated (degrees) inside a parent.
func _part(parent: Node3D, mesh: Mesh, color: Color, pos: Vector3,
		rot := Vector3.ZERO, glow := 0.0) -> MeshInstance3D:
	var part := MeshInstance3D.new()
	part.mesh = mesh
	part.material_override = Look.vinyl(color, glow)
	part.position = pos
	part.rotation_degrees = rot
	parent.add_child(part)
	return part


## An empty moving joint: parts added to it swing around its position.
func _joint(parent: Node3D, pos: Vector3, rot := Vector3.ZERO) -> Node3D:
	var joint := Node3D.new()
	joint.position = pos
	joint.rotation_degrees = rot
	parent.add_child(joint)
	return joint


func _cylinder(top: float, bottom: float, tall: float) -> CylinderMesh:
	var m := CylinderMesh.new()
	m.top_radius = top
	m.bottom_radius = bottom
	m.height = tall
	m.radial_segments = 20
	m.rings = 1
	return m


func _sphere(r: float) -> SphereMesh:
	var m := SphereMesh.new()
	m.radius = r
	m.height = r * 2.0
	m.radial_segments = 20
	m.rings = 10
	return m


func _capsule(r: float, tall: float) -> CapsuleMesh:
	var m := CapsuleMesh.new()
	m.radius = r
	m.height = tall
	m.radial_segments = 16
	m.rings = 4
	return m


func _box(x: float, y: float, z: float) -> BoxMesh:
	var m := BoxMesh.new()
	m.size = Vector3(x, y, z)
	return m


func _torus(inner: float, outer: float) -> TorusMesh:
	var m := TorusMesh.new()
	m.inner_radius = inner
	m.outer_radius = outer
	m.rings = 20
	m.ring_segments = 10
	return m


## A sphere squashed into an oval, for eyes, cheeks, haunches and wool.
func _blob_part(parent: Node3D, r: float, color: Color, pos: Vector3, scl: Vector3,
		glow := 0.0) -> MeshInstance3D:
	var part := _part(parent, _sphere(r), color, pos, Vector3.ZERO, glow)
	part.scale = scl
	return part


## Big cartoon eyes (after Peccy): a white, a dark pupil and a bright glint.
## `at` is the centre of the face, looking toward -z.
func _cartoon_eyes(head: Node3D, at: Vector3, spread: float, size: float) -> void:
	for x in [-spread, spread]:
		_blob_part(head, size, Color(0.97, 0.96, 0.93), at + Vector3(x, 0, 0), Vector3(1, 1.2, 0.6))
		_blob_part(head, size * 0.62, Color(0.05, 0.04, 0.06), at + Vector3(x, -0.004, -size * 0.45), Vector3(1, 1.15, 0.6))
		_blob_part(head, size * 0.2, Color(1, 1, 1), at + Vector3(x + size * 0.18, size * 0.28, -size * 0.7), Vector3.ONE, 2.0)


## The witch: long hair, pointed bent hat with a silver buckle, fitted robe with a
## flared skirt, a short cape, sleeves, boots and a wand with a glowing tip.
## `seated` builds the version that sits on a broom (used for the BROOM form).
## The hero always wears the team robe colour; its default is a muted navy so it
## never looks like a target to GI.
func _make_witch(seated: bool) -> Node3D:
	var root := Node3D.new()
	var rig := {}
	var lift := 0.35 if seated else 0.0
	var inner := _joint(root, Vector3(0, lift, 0))     # the whole witch, lifted when seated
	var dark := robe_color.darkened(0.18)

	# Boots (they step in the walk cycle, dangle when seated).
	var boot_pos := [Vector3(-0.13, 0.08, 0), Vector3(0.13, 0.08, 0)]
	if seated:
		boot_pos = [Vector3(-0.24, -0.1, -0.05), Vector3(-0.2, -0.1, 0.12)]
	var boot_l := _blob_part(inner, 0.09, LEATHER, boot_pos[0], Vector3(1, 0.8, 1.5))
	var boot_r := _blob_part(inner, 0.09, LEATHER, boot_pos[1], Vector3(1, 0.8, 1.5))
	rig["boot_l"] = boot_l
	rig["boot_r"] = boot_r

	# Skirt: a wide flare that sways, with a darker hem.
	var skirt := _joint(inner, Vector3(0, 0.9, 0))
	_part(skirt, _cylinder(0.2, 0.5, 0.85), robe_color, Vector3(0, -0.42, 0))
	_part(skirt, _torus(0.45, 0.53), dark, Vector3(0, -0.82, 0))
	rig["skirt"] = skirt

	# Torso: fitted bodice, shoulders, belt with a silver buckle, collar.
	var torso := _joint(inner, Vector3(0, 0.9, 0))
	_part(torso, _cylinder(0.17, 0.2, 0.46), robe_color, Vector3(0, 0.23, 0))
	_blob_part(torso, 0.2, robe_color, Vector3(0, 0.42, 0), Vector3(1.15, 0.55, 0.8))
	_part(torso, _torus(0.19, 0.24), LEATHER, Vector3(0, 0.07, 0))
	_part(torso, _box(0.1, 0.07, 0.03), SILVER, Vector3(0, 0.07, -0.21))
	_part(torso, _torus(0.12, 0.19), dark, Vector3(0, 0.52, 0))
	rig["torso"] = torso

	# Cape: short, hangs from the shoulders, sways and streams back.
	var cape := _joint(inner, Vector3(0, 1.42, 0.12))
	# A rounded shape: a flat panel would catch the sun as one big glare.
	_blob_part(cape, 0.24, dark, Vector3(0, -0.27, 0.0), Vector3(1.0, 1.25, 0.22))
	rig["cape"] = cape

	# Head: face, hair, hat.
	var head := _joint(inner, Vector3(0, 1.58, 0))
	rig["head"] = head
	_blob_part(head, 0.2, SKIN, Vector3.ZERO, Vector3(1, 0.97, 1))
	_cartoon_eyes(head, Vector3(0, -0.005, -0.165), 0.08, 0.068)
	for x in [-1.0, 1.0]:
		_part(head, _box(0.075, 0.016, 0.016), HAIR, Vector3(x * 0.085, 0.075, -0.175), Vector3(0, 0, x * -12.0))
		_blob_part(head, 0.035, Color(0.92, 0.55, 0.55), Vector3(x * 0.13, -0.065, -0.15), Vector3(1, 0.65, 0.3))
		_part(head, _sphere(0.011), Color(0.5, 0.2, 0.2), Vector3(x * 0.04, -0.092, -0.19))
	_blob_part(head, 0.026, SKIN.darkened(0.06), Vector3(0, -0.04, -0.198), Vector3(1, 0.85, 0.9))
	_part(head, _capsule(0.008, 0.065), Color(0.5, 0.2, 0.2), Vector3(0, -0.1, -0.187), Vector3(0, 0, 90))
	# Hair: a cap over the head, side locks, and a long fall down the back.
	_blob_part(head, 0.215, HAIR, Vector3(0, 0.07, 0.02), Vector3(1, 0.6, 0.95))
	_blob_part(head, 0.21, HAIR, Vector3(0, -0.03, 0.07), Vector3(1.0, 1.0, 0.85))
	for x in [-1.0, 1.0]:
		_part(head, _capsule(0.045, 0.28), HAIR, Vector3(x * 0.2, -0.1, -0.03), Vector3(0, 0, x * -4.0))
	var hair := _joint(head, Vector3(0, -0.06, 0.14))
	var fall := _blob_part(hair, 0.15, HAIR, Vector3(0, -0.3, 0.02), Vector3(1.0, 2.3, 0.55))
	fall.mesh = _sphere(0.15)
	_blob_part(hair, 0.085, HAIR, Vector3(0, -0.66, 0.03), Vector3(1.0, 1.3, 0.6))
	rig["hair"] = hair
	# Hat: wide brim, tall cone with a soft bend, silver buckle band.
	var hat := _joint(head, Vector3(0, 0.12, 0))
	rig["hat"] = hat
	_part(hat, _cylinder(0.43, 0.45, 0.035), robe_color, Vector3(0, 0, 0))
	_part(hat, _torus(0.42, 0.46), dark, Vector3(0, 0.0, 0))
	_part(hat, _cylinder(0.1, 0.27, 0.42), robe_color, Vector3(0, 0.22, 0))
	_part(hat, _cylinder(0.236, 0.255, 0.07), SILVER, Vector3(0, 0.1, 0))
	_part(hat, _box(0.1, 0.085, 0.02), SILVER.lightened(0.15), Vector3(0, 0.1, -0.255))
	_part(hat, _box(0.055, 0.045, 0.024), dark, Vector3(0, 0.1, -0.256))
	var bend := _joint(hat, Vector3(0, 0.42, 0.0))
	_part(bend, _cylinder(0.07, 0.115, 0.22), robe_color, Vector3(0, 0.1, 0))
	var tip := _joint(bend, Vector3(0, 0.2, 0.0), Vector3(25, 0, 0))
	_part(tip, _cylinder(0.0, 0.075, 0.26), robe_color, Vector3(0, 0.12, 0))
	bend.rotation_degrees = Vector3(10, 0, -10)
	rig["hat_tip"] = tip
	# The hat's bend: let the animation drive the tip's x tilt around this rest pose.

	# Arms: sleeves (flared cuffs), hands; the right hand holds the wand.
	var arm_l := _joint(inner, Vector3(-0.26, 1.4, 0))
	_part(arm_l, _cylinder(0.05, 0.085, 0.5), dark, Vector3(0, -0.25, 0))
	_part(arm_l, _sphere(0.058), SKIN, Vector3(0, -0.54, 0))
	var arm_r := _joint(inner, Vector3(0.26, 1.4, 0))
	_part(arm_r, _cylinder(0.05, 0.085, 0.5), dark, Vector3(0, -0.25, 0))
	_part(arm_r, _sphere(0.058), SKIN, Vector3(0, -0.54, 0))
	_part(arm_r, _cylinder(0.014, 0.02, 0.42), WOOD, Vector3(0, -0.68, -0.14), Vector3(225, 0, 0))
	var tip_glow := _part(arm_r, _sphere(0.04), Color(0.9, 0.95, 1.0), Vector3(0, -0.84, -0.28), Vector3.ZERO, 3.0)
	rig["arm_l"] = arm_l
	rig["arm_r"] = arm_r
	rig["tip"] = tip_glow

	if seated:
		_add_broom(root, rig)
	else:
		rig["sparks"] = null
	root.set_meta("rig", rig)
	return root


## The skinned character from models/character.glb, turned to face -z, with a
## wand in her right hand. `seated` puts her on a broom (the BROOM form).
func _make_character(seated: bool) -> Node3D:
	var root := Node3D.new()
	var rig := {}
	var body := _joint(root, Vector3(0, -0.24 if seated else 0.0, 0))
	body.rotation.y = PI                       # the model faces +z; the hero faces -z
	body.scale = Vector3.ONE * CHARACTER_SCALE
	var model: Node3D = CHARACTER.instantiate()
	body.add_child(model)
	var skeleton: Skeleton3D = model.find_children("*", "Skeleton3D", true, false)[0]
	rig["hero"] = HeroRig.new(skeleton)
	# The wand: a BoneAttachment follows the right hand; the wand runs on past the fingers.
	var hand := BoneAttachment3D.new()
	hand.bone_name = "RightHand"
	skeleton.add_child(hand)
	_part(hand, _cylinder(0.014, 0.02, 0.42), WOOD, Vector3(0, 0.2, 0.02))
	rig["tip"] = _part(hand, _sphere(0.04), Color(0.9, 0.95, 1.0), Vector3(0, 0.42, 0.02), Vector3.ZERO, 3.0)
	if seated:
		_add_broom(root, rig)
	else:
		rig["sparks"] = null
	root.set_meta("rig", rig)
	return root


## The broom under the seated witch: curved handle, bound dark twigs, sparkle trail.
func _add_broom(root: Node3D, rig: Dictionary) -> void:
	var broom := _joint(root, Vector3(0, 0.5, 0))
	# The Enchanted Broomstick model stands on its bristles, its handle leaning
	# along BROOM_AXIS (measured from the mesh), bending in its own XY plane.
	# Lay it flat: handle tip forward (-z), bend upright, bristles behind.
	var along := BROOM_AXIS.normalized()
	var bend_normal := Vector3.BACK
	var side := bend_normal.cross(along)
	var from := Basis(along, side, bend_normal)                    # model frame
	var to := Basis(Vector3.FORWARD, Vector3.UP, Vector3.RIGHT)    # where each axis goes
	var model: Node3D = BROOM_MODEL.instantiate()
	model.basis = (to * from.inverse()).scaled_local(Vector3.ONE * BROOM_SCALE)
	# Put the seat (just ahead of the bristles' binding) under the rider.
	model.position = -(model.basis * BROOM_SEAT)
	broom.add_child(model)
	broom.rotation_degrees.x = -5.0    # the handle's tip curves up: level it out
	# A faint sparkle trail behind the bristles.
	var sparks := Look.sparkles(SPARK, 24, 0.7)
	sparks.position = Vector3(0, 0, 1.3)
	sparks.emitting = false
	sparks.scale_amount_min = 0.3
	sparks.scale_amount_max = 0.7
	broom.add_child(sparks)
	rig["sparks"] = sparks


## A black cat: body, chest, head with ears (and inner ears), slit-pupil eyes,
## whiskers, four legs and a swaying two-part tail.
func _make_cat() -> Node3D:
	var root := Node3D.new()
	var rig := {}
	var body := _joint(root, Vector3(0, 0, 0))
	rig["body"] = body
	_part(body, _capsule(0.14, 0.52), FUR, Vector3(0, 0.28, 0.06), Vector3(90, 0, 0))
	_blob_part(body, 0.16, FUR, Vector3(0, 0.3, -0.17), Vector3(1, 1.05, 1.0))     # chest
	_blob_part(body, 0.165, FUR, Vector3(0, 0.28, 0.27), Vector3(1.0, 1.0, 1.0))   # hind quarters
	_blob_part(body, 0.06, Color(0.3, 0.3, 0.33), Vector3(0, 0.25, -0.2), Vector3(1, 1.2, 0.8))   # small lighter chest patch
	_part(body, _torus(0.115, 0.15), SILVER, Vector3(0, 0.37, -0.29), Vector3(-65, 0, 0))     # collar
	_blob_part(body, 0.03, SILVER, Vector3(0, 0.31, -0.405), Vector3.ONE)           # little bell

	# Head with ears, eyes, nose, whiskers.
	var head := _joint(root, Vector3(0, 0.4, -0.37))
	rig["head"] = head
	_blob_part(head, 0.145, FUR, Vector3.ZERO, Vector3(1.12, 0.95, 1.0))
	_blob_part(head, 0.075, FUR.lightened(0.1), Vector3(0, -0.04, -0.1), Vector3(1.1, 0.8, 0.9))
	_blob_part(head, 0.02, Color(0.55, 0.35, 0.38), Vector3(0, -0.012, -0.172), Vector3(1.2, 0.8, 0.8))
	for x in [-1.0, 1.0]:
		var ear := _joint(head, Vector3(x * 0.088, 0.11, 0.0), Vector3(0, 0, x * -14.0))
		_part(ear, _cylinder(0.0, 0.065, 0.15), FUR, Vector3(0, 0.07, 0))
		_part(ear, _cylinder(0.0, 0.045, 0.1), Color(0.42, 0.26, 0.3), Vector3(0, 0.055, -0.018), Vector3(-8, 0, 0))
		# Eye: amber-grey glow with a slit pupil.
		_blob_part(head, 0.036, Color(0.9, 0.82, 0.45), Vector3(x * 0.065, 0.025, -0.115), Vector3(1.0, 1.15, 0.5), 1.2)
		_blob_part(head, 0.02, Color(0.02, 0.02, 0.03), Vector3(x * 0.065, 0.025, -0.133), Vector3(0.28, 1.3, 0.3))
		_blob_part(head, 0.008, Color(1, 1, 1), Vector3(x * 0.065 + 0.01, 0.04, -0.14), Vector3.ONE, 2.0)
		# Three whiskers each side.
		for i in 3:
			var whisker := _part(head, _cylinder(0.003, 0.002, 0.2), Color(0.8, 0.8, 0.82),
				Vector3(x * 0.15, -0.035 - i * 0.012, -0.1),
				Vector3(0, x * (-62.0 + i * 16.0), 90.0 - x * (i - 1) * 8.0))
			whisker.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF

	# Legs swing from the hips; paws are small ovals.
	for leg_info in [["leg_fl", -0.09, -0.17], ["leg_fr", 0.09, -0.17], ["leg_bl", -0.1, 0.27], ["leg_br", 0.1, 0.27]]:
		var hip := _joint(root, Vector3(leg_info[1], 0.25, leg_info[2]))
		_part(hip, _cylinder(0.04, 0.032, 0.24), FUR, Vector3(0, -0.11, 0))
		_blob_part(hip, 0.045, FUR, Vector3(0, -0.235, -0.02), Vector3(1, 0.7, 1.35))
		rig[leg_info[0]] = hip

	# Tail: two joints, so it curves and swishes.
	var tail1 := _joint(root, Vector3(0, 0.33, 0.4), Vector3(50, 0, 0))
	_part(tail1, _capsule(0.032, 0.34), FUR, Vector3(0, 0.15, 0))
	var tail2 := _joint(tail1, Vector3(0, 0.3, 0), Vector3(-40, 0, 0))
	_part(tail2, _capsule(0.028, 0.3), FUR, Vector3(0, 0.12, 0))
	rig["tail1"] = tail1
	rig["tail2"] = tail2
	root.set_meta("rig", rig)
	return root


## A squat olive frog: big eyes on top, a wide mouth, folded back legs.
func _make_frog() -> Node3D:
	var root := Node3D.new()
	var rig := {}
	_blob_part(root, 0.3, FROG_SKIN, Vector3(0, 0.25, 0), Vector3(1.0, 0.72, 1.15))
	_blob_part(root, 0.24, FROG_BELLY, Vector3(0, 0.17, -0.08), Vector3(1.0, 0.7, 1.05))
	for p in [Vector3(-0.1, 0.45, 0.12), Vector3(0.14, 0.43, 0.2), Vector3(0.0, 0.4, 0.02)]:
		_blob_part(root, 0.04, FROG_SKIN.darkened(0.25), p, Vector3(1, 0.4, 1))   # back spots
	# Wide mouth and a throat that puffs.
	_part(root, _capsule(0.012, 0.36), Color(0.2, 0.1, 0.1), Vector3(0, 0.24, -0.335), Vector3(0, 0, 90))
	for x in [-1.0, 1.0]:
		_part(root, _capsule(0.012, 0.07), Color(0.2, 0.1, 0.1), Vector3(x * 0.19, 0.262, -0.29), Vector3(0, x * 35.0, 90 + x * 25.0))
		_blob_part(root, 0.035, Color(0.85, 0.55, 0.5), Vector3(x * 0.22, 0.18, -0.29), Vector3(1, 0.7, 0.4))
		_blob_part(root, 0.02, FROG_SKIN.darkened(0.3), Vector3(x * 0.05, 0.31, -0.325), Vector3.ONE)   # nostrils
	var throat := _blob_part(root, 0.1, FROG_BELLY, Vector3(0, 0.15, -0.26), Vector3(1.2, 0.7, 0.7))
	rig["throat"] = throat
	# Big eyes on top of the head.
	var eyes := _joint(root, Vector3(0, 0.42, -0.14))
	for x in [-1.0, 1.0]:
		_blob_part(eyes, 0.1, FROG_SKIN, Vector3(x * 0.14, 0.0, 0.0), Vector3(1, 0.9, 1))
		_blob_part(eyes, 0.078, Color(0.97, 0.96, 0.9), Vector3(x * 0.14, 0.05, -0.04), Vector3.ONE)
		_blob_part(eyes, 0.05, Color(0.04, 0.04, 0.05), Vector3(x * 0.14, 0.055, -0.095), Vector3(1, 1.1, 0.6))
		_blob_part(eyes, 0.016, Color(1, 1, 1), Vector3(x * 0.14 + 0.02, 0.085, -0.125), Vector3.ONE, 2.0)
	rig["eyes"] = eyes
	# Back legs: folded thighs and flat feet; front legs: small arms.
	for x in [-1.0, 1.0]:
		var leg := _joint(root, Vector3(x * 0.26, 0.2, 0.1))
		_blob_part(leg, 0.14, FROG_SKIN, Vector3(x * 0.02, 0.0, 0.03), Vector3(0.55, 1.0, 1.3))
		_blob_part(leg, 0.075, FROG_SKIN, Vector3(x * 0.02, -0.12, -0.12), Vector3(0.6, 0.5, 1.9))
		for t in 3:
			_blob_part(leg, 0.025, FROG_BELLY, Vector3(x * 0.02 + (t - 1) * 0.04, -0.15, -0.27), Vector3(1, 0.5, 1.4))
		rig["leg_l" if x < 0 else "leg_r"] = leg
		_part(root, _capsule(0.035, 0.18), FROG_SKIN, Vector3(x * 0.15, 0.1, -0.24), Vector3(-25, 0, x * 8.0))
		_blob_part(root, 0.04, FROG_BELLY, Vector3(x * 0.15, 0.02, -0.3), Vector3(1.3, 0.5, 1.3))
	root.set_meta("rig", rig)
	return root


## A fluffy sheep: a cloud of wool spheres, dark face, ears and legs.
func _make_sheep() -> Node3D:
	var root := Node3D.new()
	var rig := {}
	var wool := _joint(root, Vector3(0, 0, 0))
	rig["wool"] = wool
	_blob_part(wool, 0.4, WOOL, Vector3(0, 0.58, 0.02), Vector3(1.0, 0.9, 1.25))
	# Many wool puffs around the body make the fluffy outline.
	for i in 16:
		var a := float(i) * 2.399      # golden angle: spreads the puffs evenly
		var h := (float(i) / 15.0) * 0.8 - 0.4
		var ring := sqrt(maxf(1.0 - (h / 0.5) * (h / 0.5), 0.2))
		var p := Vector3(cos(a) * 0.3 * ring, 0.6 + h * 0.6, sin(a) * 0.42 * ring + 0.02)
		_blob_part(wool, 0.17 + 0.03 * sin(float(i)), WOOL.darkened(0.03 * (i % 3)), p, Vector3.ONE)
	_blob_part(wool, 0.16, WOOL, Vector3(0, 0.88, -0.1), Vector3.ONE)
	_blob_part(wool, 0.15, WOOL, Vector3(0, 0.62, 0.5), Vector3.ONE)   # tail puff
	var head := _joint(root, Vector3(0, 0.7, -0.45))
	rig["head"] = head
	_blob_part(head, 0.15, FUR.lightened(0.05), Vector3(0, 0, -0.05), Vector3(0.9, 1.05, 1.15))
	_blob_part(head, 0.12, WOOL, Vector3(0, 0.15, 0.02), Vector3(1.0, 0.7, 1.0))   # fluffy fringe
	_blob_part(head, 0.05, Color(0.45, 0.35, 0.36), Vector3(0, -0.04, -0.18), Vector3(1.2, 0.8, 0.8))
	for x in [-1.0, 1.0]:
		_blob_part(head, 0.032, Color(0.97, 0.96, 0.9), Vector3(x * 0.07, 0.04, -0.15), Vector3(1, 1.2, 0.6))
		_blob_part(head, 0.02, Color(0.03, 0.03, 0.04), Vector3(x * 0.07, 0.04, -0.17), Vector3(1, 1.2, 0.6))
		_blob_part(head, 0.007, Color(1, 1, 1), Vector3(x * 0.07 + 0.008, 0.05, -0.185), Vector3.ONE, 2.0)
		var ear := _joint(head, Vector3(x * 0.14, 0.04, 0.0), Vector3(0, 0, x * -50.0))
		_blob_part(ear, 0.06, FUR.lightened(0.05), Vector3(x * 0.07, 0, 0), Vector3(1.6, 0.4, 0.9))
		rig["ear_l" if x < 0 else "ear_r"] = ear
	for leg_info in [["leg_fl", -0.17, -0.25], ["leg_fr", 0.17, -0.25], ["leg_bl", -0.17, 0.27], ["leg_br", 0.17, 0.27]]:
		var hip := _joint(root, Vector3(leg_info[1], 0.34, leg_info[2]))
		_part(hip, _cylinder(0.055, 0.045, 0.3), FUR, Vector3(0, -0.15, 0))
		_blob_part(hip, 0.055, FUR.darkened(0.2), Vector3(0, -0.3, 0), Vector3(1, 0.6, 1.2))
		rig[leg_info[0]] = hip
	root.set_meta("rig", rig)
	return root
