extends CharacterBody3D
## The hero. Three forms, each moving its own way:
##   WIZARD - runs on the ground, jumps, casts a spell with the left click
##   BROOM  - flies: W/S forward and back, A/D sideways, Space up, Shift down
##   CAT    - small and quick, fits under the tables, cannot cast
##   FROG   - slow, but jumps very high (a curse in the duel)
##   SHEEP  - slow and woolly (a curse in the duel)
## The mouse turns the hero left and right, and tilts the camera a little.
## Keys mean screen directions (no tank controls): GI's PROMPTS.md found
## that works far better.

signal cast_spell(origin: Vector3, direction: Vector3, caster: Node3D)

const Look = preload("res://scripts/look.gd")
const SHADOW_SHADER := preload("res://shaders/contact_shadow.gdshader")

enum Form { WIZARD, BROOM, CAT, FROG, SHEEP }
const FORM_NAMES := ["WIZARD", "BROOM", "CAT", "FROG", "SHEEP"]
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

const NAVY := Color(0.12, 0.12, 0.2)
const SKIN := Color(0.95, 0.8, 0.68)
const WOOD := Color(0.4, 0.26, 0.14)
const STRAW := Color(0.42, 0.32, 0.2)   # dark twigs: a pale tail read as "yellow" to GI
const FUR := Color(0.16, 0.16, 0.18)
const FROG_SKIN := Color(0.42, 0.4, 0.22)   # dull olive: GI may be told to find a GREEN potion
const WOOL := Color(0.95, 0.94, 0.9)

var robe_color := NAVY         # set before adding the hero to the scene
var own_camera := true         # false when another viewport films this hero
var form: int = Form.WIZARD
var is_down: Callable          # set by main: asks "is this key held?" by GI key name
var assist_alt := NAN          # broom only: the height the flight assist drifts to
var frozen_for := 0.0          # seconds the hero cannot move (during the curse)
var camera: Camera3D

var _pitch := -0.3
var _cooldown := 0.0
var _shape: CollisionShape3D
var _pivot: Node3D
var _arm: SpringArm3D
var _models: Array[Node3D] = []
var _bob := 0.0
var _blob: MeshInstance3D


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
	_models = [_make_wizard(), _make_broom(), _make_cat(), _make_frog(), _make_sheep()]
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
	var capsule := CapsuleShape3D.new()
	capsule.radius = RADIUS[form]
	capsule.height = HEIGHT[form]
	_shape.shape = capsule
	_shape.position.y = HEIGHT[form] / 2.0
	_pivot.position.y = EYE[form]
	_arm.spring_length = ARM[form]
	for i in _models.size():
		_models[i].visible = i == form
	_blob.visible = form != Form.BROOM
	if form == Form.BROOM:
		position.y += 0.6
	else:
		assist_alt = NAN
	velocity = Vector3.ZERO


## Mouse movement: turn left/right, tilt the camera up/down a little.
func look(dx: float, dy: float) -> void:
	rotation.y -= dx * TURN_PER_PIXEL
	_pitch = clampf(_pitch - dy * TILT_PER_PIXEL, -0.75, -0.08)
	_pivot.rotation.x = _pitch


## Left click: fire a spell straight ahead (wizard form only).
func cast() -> void:
	if form != Form.WIZARD or _cooldown > 0.0 or frozen_for > 0.0:
		return
	_cooldown = 0.35
	var ahead := -global_transform.basis.z
	cast_spell.emit(global_position + Vector3.UP * 1.3 + ahead * 0.7, ahead, self)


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
	if frozen_for > 0.0:
		frozen_for -= delta
		velocity.x = move_toward(velocity.x, 0.0, 30.0 * delta)
		velocity.z = move_toward(velocity.z, 0.0, 30.0 * delta)
		velocity.y = 0.0 if form == Form.BROOM else velocity.y - GRAVITY * delta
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
		# Lean into the turn and the climb, so the flying reads on screen.
		_models[form].rotation.x = lerpf(_models[form].rotation.x, -velocity.y * 0.04, 0.1)
		_models[form].rotation.z = lerpf(_models[form].rotation.z, -sideways * 0.25, 0.1)
	else:
		var target: Vector3 = wish * SPEED[form]
		var grip := 10.0 if is_on_floor() else 3.0
		velocity.x = lerpf(velocity.x, target.x, clampf(grip * delta, 0.0, 1.0))
		velocity.z = lerpf(velocity.z, target.z, clampf(grip * delta, 0.0, 1.0))
		velocity.y -= GRAVITY * delta
		if is_on_floor() and _held("Space"):
			velocity.y = JUMP[form]
		# A small bob while moving.
		if wish.length() > 0.1 and is_on_floor():
			_bob += delta * (14.0 if form == Form.CAT else 10.0)
		_models[form].position.y = absf(sin(_bob)) * 0.06
	move_and_slide()


# ---------------------------------------------------------------- models ----

func _part(parent: Node3D, mesh: Mesh, color: Color, pos: Vector3,
		rot := Vector3.ZERO, glow := 0.0) -> MeshInstance3D:
	var part := MeshInstance3D.new()
	part.mesh = mesh
	part.material_override = Look.vinyl(color, glow)
	part.position = pos
	part.rotation_degrees = rot
	parent.add_child(part)
	return part


func _cylinder(top: float, bottom: float, tall: float) -> CylinderMesh:
	var m := CylinderMesh.new()
	m.top_radius = top
	m.bottom_radius = bottom
	m.height = tall
	return m


func _sphere(r: float) -> SphereMesh:
	var m := SphereMesh.new()
	m.radius = r
	m.height = r * 2.0
	return m


## A robed wizard with a pointed hat and a wand. White scarf on purpose: the
## hero is always the nearest thing to the camera, so it must not share a
## colour with anything GI is told to find.
func _make_wizard(lift := 0.0) -> Node3D:
	var root := Node3D.new()
	_part(root, _cylinder(0.22, 0.42, 1.25), robe_color, Vector3(0, 0.62 + lift, 0))
	var scarf := TorusMesh.new()
	scarf.inner_radius = 0.14
	scarf.outer_radius = 0.27
	_part(root, scarf, Color(0.92, 0.92, 0.92), Vector3(0, 1.25 + lift, 0))
	_part(root, _sphere(0.2), SKIN, Vector3(0, 1.45 + lift, 0))
	# Big round cartoon eyes (after Peccy's face): white, a black pupil, a glint.
	for x in [-0.075, 0.075]:
		var white := _part(root, _sphere(0.062), Color(0.97, 0.96, 0.93), Vector3(x, 1.49 + lift, -0.16))
		white.scale = Vector3(1, 1.15, 0.6)
		_part(root, _sphere(0.034), Color(0.04, 0.04, 0.05), Vector3(x, 1.49 + lift, -0.2))
		_part(root, _sphere(0.011), Color(1, 1, 1), Vector3(x + 0.012, 1.505 + lift, -0.226), Vector3.ZERO, 2.0)
	var nose := _part(root, _sphere(0.035), SKIN.darkened(0.08), Vector3(0, 1.43 + lift, -0.2))
	nose.scale = Vector3(1, 0.9, 0.9)
	# A belt, sleeves and hands; the right hand holds the wand.
	var belt := TorusMesh.new()
	belt.inner_radius = 0.29
	belt.outer_radius = 0.35
	_part(root, belt, Color(0.25, 0.2, 0.16), Vector3(0, 0.82 + lift, 0))
	var sleeve := _cylinder(0.07, 0.12, 0.55)
	_part(root, sleeve, robe_color.darkened(0.1), Vector3(-0.3, 1.02 + lift, -0.05), Vector3(10, 0, -25))
	_part(root, sleeve, robe_color.darkened(0.1), Vector3(0.32, 1.0 + lift, -0.16), Vector3(-55, 0, 20))
	_part(root, _sphere(0.06), SKIN, Vector3(-0.42, 0.77 + lift, -0.02))
	_part(root, _sphere(0.06), SKIN, Vector3(0.38, 0.98 + lift, -0.36))
	# The hat: brim, a pale band, a tall cone and a tip that flops to one side.
	_part(root, _cylinder(0.42, 0.44, 0.035), robe_color, Vector3(0, 1.58 + lift, 0))
	_part(root, _cylinder(0.25, 0.26, 0.07), Color(0.85, 0.84, 0.8), Vector3(0, 1.63 + lift, 0))
	_part(root, _cylinder(0.11, 0.26, 0.42), robe_color, Vector3(0, 1.8 + lift, 0))
	_part(root, _cylinder(0.0, 0.11, 0.3), robe_color, Vector3(0.05, 2.1 + lift, 0.03), Vector3(10, 0, -22))
	_part(root, _cylinder(0.015, 0.025, 0.45), WOOD, Vector3(0.4, 1.12 + lift, -0.5), Vector3(-60, 0, 0))
	_part(root, _sphere(0.035), Color(0.9, 0.95, 1.0), Vector3(0.4, 1.24 + lift, -0.7), Vector3.ZERO, 3.0)
	return root


## The wizard sitting on a broom.
func _make_broom() -> Node3D:
	var root := _make_wizard(0.1)
	_part(root, _cylinder(0.05, 0.05, 2.6), WOOD, Vector3(0, 0.55, -0.1), Vector3(90, 0, 0))
	_part(root, _cylinder(0.05, 0.16, 0.6), STRAW, Vector3(0, 0.55, 1.4), Vector3(-90, 0, 0))
	return root


## A small dark cat with pointed ears and a tail.
func _make_cat() -> Node3D:
	var root := Node3D.new()
	var body := CapsuleMesh.new()
	body.radius = 0.16
	body.height = 0.7
	_part(root, body, FUR, Vector3(0, 0.28, 0), Vector3(90, 0, 0))
	_part(root, _sphere(0.15), FUR, Vector3(0, 0.42, -0.38))
	_part(root, _cylinder(0.0, 0.055, 0.13), FUR, Vector3(-0.08, 0.58, -0.38))
	_part(root, _cylinder(0.0, 0.055, 0.13), FUR, Vector3(0.08, 0.58, -0.38))
	_part(root, _sphere(0.03), Color(1, 1, 1), Vector3(-0.06, 0.45, -0.52), Vector3.ZERO, 2.0)
	_part(root, _sphere(0.03), Color(1, 1, 1), Vector3(0.06, 0.45, -0.52), Vector3.ZERO, 2.0)
	_part(root, _sphere(0.016), Color(0.02, 0.02, 0.02), Vector3(-0.06, 0.45, -0.545))
	_part(root, _sphere(0.016), Color(0.02, 0.02, 0.02), Vector3(0.06, 0.45, -0.545))
	_part(root, _cylinder(0.02, 0.035, 0.5), FUR, Vector3(0, 0.5, 0.42), Vector3(-35, 0, 0))
	for x in [-0.09, 0.09]:
		for z in [-0.22, 0.22]:
			_part(root, _cylinder(0.035, 0.035, 0.22), FUR, Vector3(x, 0.11, z))
	return root


## A squat olive frog with big white eyes.
func _make_frog() -> Node3D:
	var root := Node3D.new()
	var body := _sphere(0.32)
	body.height = 0.4
	_part(root, body, FROG_SKIN, Vector3(0, 0.22, 0))
	_part(root, _sphere(0.11), Color(1, 1, 1), Vector3(-0.14, 0.42, -0.18))
	_part(root, _sphere(0.11), Color(1, 1, 1), Vector3(0.14, 0.42, -0.18))
	_part(root, _sphere(0.05), Color(0.05, 0.05, 0.05), Vector3(-0.14, 0.44, -0.28))
	_part(root, _sphere(0.05), Color(0.05, 0.05, 0.05), Vector3(0.14, 0.44, -0.28))
	for x in [-0.24, 0.24]:
		var leg := _sphere(0.13)
		leg.height = 0.14
		_part(root, leg, FROG_SKIN, Vector3(x, 0.07, 0.12))
	return root


## A round woolly sheep with a dark face.
func _make_sheep() -> Node3D:
	var root := Node3D.new()
	_part(root, _sphere(0.42), WOOL, Vector3(0, 0.55, 0))
	for p in [Vector3(-0.2, 0.75, 0.1), Vector3(0.2, 0.75, -0.1), Vector3(0, 0.85, 0.15)]:
		_part(root, _sphere(0.22), WOOL, p)
	_part(root, _sphere(0.17), FUR, Vector3(0, 0.62, -0.45))
	_part(root, _cylinder(0.02, 0.06, 0.15), FUR, Vector3(-0.15, 0.68, -0.45), Vector3(0, 0, 70))
	_part(root, _cylinder(0.02, 0.06, 0.15), FUR, Vector3(0.15, 0.68, -0.45), Vector3(0, 0, -70))
	for x in [-0.18, 0.18]:
		for z in [-0.2, 0.2]:
			_part(root, _cylinder(0.05, 0.05, 0.3), FUR, Vector3(x, 0.15, z))
	return root
