extends Node3D
## Builds the level out of simple shapes, and runs the things that move in it:
## the troll, spell bolts, the sky rings and the white marker over the target.
##
## The route runs toward -Z:
##   courtyard -> yellow door -> troll hall -> red broom -> five blue rings
##   -> purple platform (the witch's curse) -> table hall, as a cat
##   -> green potion -> yellow portal
##
## Colour rules, from GI's PROMPTS.md: everything GI is told to find has its
## own plain colour (yellow, green, red, blue, purple), the rest of the world
## is grey, brown or dull, and only the current target is lit up.

signal troll_died

const STONE := Color(0.56, 0.54, 0.51)
const DARK_STONE := Color(0.36, 0.34, 0.33)
const GRASS := Color(0.24, 0.32, 0.22)
const WOOD := Color(0.42, 0.28, 0.16)
const IRON := Color(0.22, 0.22, 0.24)
const YELLOW := Color(1.0, 0.82, 0.1)
const GREEN := Color(0.2, 0.85, 0.25)
const RED := Color(0.95, 0.15, 0.12)
const BLUE := Color(0.15, 0.45, 1.0)
const PURPLE := Color(0.6, 0.2, 0.9)
const DIM := Color(0.45, 0.45, 0.48)

const RING_POINTS := [
	Vector3(0, 4, -84), Vector3(-9, 6, -104), Vector3(3, 9, -124),
	Vector3(12, 6, -144), Vector3(3, 4.5, -162),
]
const RING_RADIUS := 3.2

var arch: Node3D
var troll: Node3D
var troll_hp := 3
var broom_item: Node3D
var rings: Array[Node3D] = []
var platform: Node3D
var witch: Node3D
var potion: Node3D
var portal: Node3D

var _troll_body_mat: StandardMaterial3D
var _troll_flash := 0.0
var _gate: Node3D
var _sky_wall: StaticBody3D
var _ring_mats: Array[StandardMaterial3D] = []
var _marker: Node3D
var _marker_target: Node3D
var _marker_height := 3.0
var _bolts: Array[Node3D] = []
var _time := 0.0


func _ready() -> void:
	_build_sky()
	_build_courtyard()
	_build_troll_hall()
	_build_pitch()
	_build_table_hall()
	_marker = _mesh(_cone(0.45, 0.9), _mat(Color(1, 1, 1), 2.5), Vector3.ZERO)
	_marker.rotation_degrees.x = 180


# ------------------------------------------------------------- helpers ----

func _mat(color: Color, glow := 0.0) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_color = color
	m.roughness = 0.9
	if glow > 0.0:
		m.emission_enabled = true
		m.emission = color
		m.emission_energy_multiplier = glow
	return m


func _mesh(mesh: Mesh, material: Material, pos: Vector3, parent: Node3D = null) -> MeshInstance3D:
	var instance := MeshInstance3D.new()
	instance.mesh = mesh
	instance.material_override = material
	instance.position = pos
	if parent:
		parent.add_child(instance)
	else:
		add_child(instance)
	return instance


func _box_mesh(size: Vector3) -> BoxMesh:
	var m := BoxMesh.new()
	m.size = size
	return m


func _cone(radius: float, tall: float) -> CylinderMesh:
	var m := CylinderMesh.new()
	m.top_radius = 0.0
	m.bottom_radius = radius
	m.height = tall
	return m


func _cylinder(radius: float, tall: float) -> CylinderMesh:
	var m := CylinderMesh.new()
	m.top_radius = radius
	m.bottom_radius = radius
	m.height = tall
	return m


func _sphere(r: float) -> SphereMesh:
	var m := SphereMesh.new()
	m.radius = r
	m.height = r * 2.0
	return m


func _ring_mesh(radius: float, thickness: float) -> TorusMesh:
	var m := TorusMesh.new()
	m.inner_radius = radius - thickness
	m.outer_radius = radius + thickness
	m.rings = 48
	return m


## A solid box. With show=false it is an invisible wall.
func _block(pos: Vector3, size: Vector3, color: Color, show := true) -> StaticBody3D:
	var body := StaticBody3D.new()
	body.position = pos
	var shape := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = size
	shape.shape = box
	body.add_child(shape)
	if show:
		_mesh(_box_mesh(size), _mat(color), Vector3.ZERO, body)
	add_child(body)
	return body


func _tower(pos: Vector3, radius: float, tall: float) -> void:
	_mesh(_cylinder(radius, tall), _mat(DARK_STONE), pos + Vector3(0, tall / 2.0, 0))
	_mesh(_cone(radius * 1.25, radius * 2.4), _mat(Color(0.26, 0.25, 0.3)), pos + Vector3(0, tall + radius * 1.2, 0))


func _light(pos: Vector3, color: Color, energy: float, reach: float, parent: Node3D = null) -> void:
	var lamp := OmniLight3D.new()
	lamp.light_color = color
	lamp.light_energy = energy
	lamp.omni_range = reach
	lamp.position = pos
	if parent:
		parent.add_child(lamp)
	else:
		add_child(lamp)


# --------------------------------------------------------------- level ----

func _build_sky() -> void:
	var sky_material := ProceduralSkyMaterial.new()
	sky_material.sky_top_color = Color(0.36, 0.38, 0.48)
	sky_material.sky_horizon_color = Color(0.82, 0.72, 0.66)
	sky_material.ground_horizon_color = Color(0.5, 0.45, 0.42)
	sky_material.ground_bottom_color = Color(0.2, 0.19, 0.18)
	var sky := Sky.new()
	sky.sky_material = sky_material
	var env := Environment.new()
	env.background_mode = Environment.BG_SKY
	env.sky = sky
	env.ambient_light_source = Environment.AMBIENT_SOURCE_SKY
	env.ambient_light_energy = 0.7
	env.tonemap_mode = Environment.TONE_MAPPER_FILMIC
	env.glow_enabled = true
	env.glow_intensity = 0.6
	env.fog_enabled = true
	env.fog_light_color = Color(0.7, 0.66, 0.65)
	env.fog_density = 0.004
	var world_env := WorldEnvironment.new()
	world_env.environment = env
	add_child(world_env)
	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-42, 35, 0)
	sun.light_color = Color(1.0, 0.92, 0.82)
	sun.light_energy = 1.25
	sun.shadow_enabled = true
	sun.directional_shadow_max_distance = 120.0
	add_child(sun)


## Start area: a stone courtyard, z 12 to -30, with the yellow door at the end.
func _build_courtyard() -> void:
	_block(Vector3(0, -0.5, -9), Vector3(16, 1, 42), STONE)
	_block(Vector3(-8.5, 3, -25), Vector3(1, 6, 74), DARK_STONE)
	_block(Vector3(8.5, 3, -25), Vector3(1, 6, 74), DARK_STONE)
	_block(Vector3(0, 3, 12.5), Vector3(18, 6, 1), DARK_STONE)
	for spot in [Vector3(-11, 0, 10), Vector3(11, 0, 10), Vector3(-11, 0, -30), Vector3(11, 0, -30)]:
		_tower(spot, 2.2, 11.0)
	# Dull banners, for the castle look (kept dull so GI does not chase them).
	for z in [-4.0, -16.0]:
		_mesh(_box_mesh(Vector3(0.1, 2.6, 1.3)), _mat(Color(0.35, 0.16, 0.16)), Vector3(-7.9, 3.4, z))
		_mesh(_box_mesh(Vector3(0.1, 2.6, 1.3)), _mat(Color(0.35, 0.16, 0.16)), Vector3(7.9, 3.4, z))
	# The wall with the door in it, at z = -30.
	_block(Vector3(-5.25, 3, -30), Vector3(5.5, 6, 1), DARK_STONE)
	_block(Vector3(5.25, 3, -30), Vector3(5.5, 6, 1), DARK_STONE)
	_block(Vector3(0, 5.25, -30), Vector3(5, 1.5, 1), DARK_STONE)
	arch = Node3D.new()
	arch.position = Vector3(0, 0, -30)
	add_child(arch)
	var gold := _mat(YELLOW, 1.6)
	_mesh(_box_mesh(Vector3(0.45, 4.5, 1.2)), gold, Vector3(-2.4, 2.25, 0), arch)
	_mesh(_box_mesh(Vector3(0.45, 4.5, 1.2)), gold, Vector3(2.4, 2.25, 0), arch)
	_mesh(_box_mesh(Vector3(5.25, 0.45, 1.2)), gold, Vector3(0, 4.5, 0), arch)
	_light(Vector3(0, 2.5, 1.5), YELLOW, 1.5, 8.0, arch)


## Troll hall: z -30 to -62. The green troll paces; the iron gate opens when it falls.
func _build_troll_hall() -> void:
	_block(Vector3(0, -0.5, -46), Vector3(16, 1, 32), Color(0.42, 0.4, 0.38))
	_gate = _block(Vector3(0, 3, -62), Vector3(16, 6, 1), IRON)
	for x in [-6.0, -3.0, 0.0, 3.0, 6.0]:
		_mesh(_box_mesh(Vector3(0.25, 6, 1.2)), _mat(Color(0.3, 0.3, 0.32)), Vector3(x, 0, 0), _gate)

	troll = AnimatableBody3D.new()
	troll.position = Vector3(0, 0, -48)
	add_child(troll)
	var shape := CollisionShape3D.new()
	var capsule := CapsuleShape3D.new()
	capsule.radius = 1.0
	capsule.height = 3.6
	shape.shape = capsule
	shape.position.y = 1.8
	troll.add_child(shape)
	_troll_body_mat = _mat(GREEN, 0.25)
	var body := CapsuleMesh.new()
	body.radius = 0.95
	body.height = 3.0
	_mesh(body, _troll_body_mat, Vector3(0, 1.5, 0), troll)
	_mesh(_sphere(0.6), _troll_body_mat, Vector3(0, 3.3, -0.1), troll)
	var arm := CapsuleMesh.new()
	arm.radius = 0.28
	arm.height = 1.8
	_mesh(arm, _troll_body_mat, Vector3(-1.2, 1.9, 0), troll)
	_mesh(arm, _troll_body_mat, Vector3(1.2, 1.9, 0), troll)
	var club := _mesh(_cylinder(0.22, 2.0), _mat(WOOD), Vector3(1.4, 1.6, -0.6), troll)
	club.rotation_degrees.x = -50
	_mesh(_sphere(0.09), _mat(Color(1, 1, 1), 2.0), Vector3(-0.22, 3.45, -0.62), troll)
	_mesh(_sphere(0.09), _mat(Color(1, 1, 1), 2.0), Vector3(0.22, 3.45, -0.62), troll)


## The open field (a Quidditch pitch, if you like), z -62 to -190: the red broom,
## five blue rings in the sky, then the purple platform where the witch waits.
func _build_pitch() -> void:
	_block(Vector3(0, -0.5, -126), Vector3(80, 1, 128), GRASS)
	# Invisible walls so a flyer stays on the pitch; low visible walls for the look.
	_block(Vector3(-40.5, 15, -126), Vector3(1, 30, 128), DIM, false)
	_block(Vector3(40.5, 15, -126), Vector3(1, 30, 128), DIM, false)
	_block(Vector3(0, 30.5, -126), Vector3(80, 1, 128), DIM, false)
	_block(Vector3(-24.25, 15, -62.6), Vector3(31.5, 30, 1), DIM, false)
	_block(Vector3(24.25, 15, -62.6), Vector3(31.5, 30, 1), DIM, false)
	_block(Vector3(-23.25, 15, -190.5), Vector3(33.5, 30, 1), DIM, false)
	_block(Vector3(23.25, 15, -190.5), Vector3(33.5, 30, 1), DIM, false)
	for x in [-40.0, 40.0]:
		_mesh(_box_mesh(Vector3(1, 4, 128)), _mat(DARK_STONE), Vector3(x, 2, -126))
	_mesh(_box_mesh(Vector3(31.5, 8, 1)), _mat(DARK_STONE), Vector3(-24.25, 4, -62.6))
	_mesh(_box_mesh(Vector3(31.5, 8, 1)), _mat(DARK_STONE), Vector3(24.25, 4, -62.6))
	for spot in [Vector3(-34, 0, -90), Vector3(34, 0, -110), Vector3(-34, 0, -140), Vector3(34, 0, -165)]:
		_tower(spot, 3.0, 9.0)
	# Far hills, to give the sky a horizon.
	for i in 9:
		var x := -120.0 + i * 30.0
		_mesh(_cone(30.0, 26.0 + (i % 3) * 8.0), _mat(Color(0.3, 0.33, 0.32)), Vector3(x, 10, -260))

	# The red broom on a stone stand, just past the gate.
	_block(Vector3(0, 0.5, -68), Vector3(1.4, 1, 1.4), STONE)
	broom_item = Node3D.new()
	broom_item.position = Vector3(0, 1.6, -68)
	add_child(broom_item)
	var stick := _mesh(_cylinder(0.08, 2.4), _mat(RED, 1.5), Vector3.ZERO, broom_item)
	stick.rotation_degrees.z = 90
	var bristles := _mesh(_cone(0.35, 0.8), _mat(RED, 1.0), Vector3(1.45, 0, 0), broom_item)
	bristles.rotation_degrees.z = 90
	_light(Vector3(0, 0.5, 0), RED, 1.2, 6.0, broom_item)

	# Five rings. Only the next one is lit blue; the rest wait in grey.
	for point in RING_POINTS:
		var ring := Node3D.new()
		ring.position = point
		add_child(ring)
		var material := _mat(DIM)
		var torus := _mesh(_ring_mesh(RING_RADIUS, 0.3), material, Vector3.ZERO, ring)
		torus.rotation_degrees.x = 90
		var post_height: float = point.y - RING_RADIUS
		if post_height > 0.2:
			_mesh(_cylinder(0.15, post_height), _mat(DARK_STONE), Vector3(0, -RING_RADIUS - post_height / 2.0, 0), ring)
		rings.append(ring)
		_ring_mats.append(material)
	# Until every ring is flown, an invisible wall keeps the flyer off the platform.
	_sky_wall = _block(Vector3(0, 15, -170), Vector3(80, 30, 1), DIM, false)

	# The witch's purple platform.
	platform = Node3D.new()
	platform.position = Vector3(0, 0, -179)
	add_child(platform)
	_block(Vector3(0, 0.15, -179), Vector3(14, 0.3, 12), Color(0.42, 0.2, 0.55))
	witch = Node3D.new()
	witch.position = Vector3(4.5, 0.3, -183)
	add_child(witch)
	var robe := CylinderMesh.new()
	robe.top_radius = 0.2
	robe.bottom_radius = 0.5
	robe.height = 1.5
	_mesh(robe, _mat(PURPLE, 0.6), Vector3(0, 0.75, 0), witch)
	_mesh(_sphere(0.22), _mat(Color(0.75, 0.85, 0.7)), Vector3(0, 1.7, 0), witch)
	_mesh(_cone(0.32, 0.8), _mat(PURPLE, 0.6), Vector3(0, 2.2, 0), witch)


## Table hall: z -190 to -262. Long tables run under the walls; only a cat fits under.
func _build_table_hall() -> void:
	_block(Vector3(0, -0.5, -226), Vector3(13, 1, 72), Color(0.36, 0.26, 0.18))
	_block(Vector3(-6.5, 3, -226), Vector3(1, 6, 72), DARK_STONE)
	_block(Vector3(6.5, 3, -226), Vector3(1, 6, 72), DARK_STONE)
	_block(Vector3(0, 3, -262.5), Vector3(14, 6, 1), DARK_STONE)
	for z in [-202.0, -216.0, -230.0]:
		# The wall above the table: bottom at 0.9 m, so the 1.8 m wizard is stopped.
		_block(Vector3(0, 3.45, z), Vector3(12, 5.1, 1), STONE)
		_mesh(_box_mesh(Vector3(12, 0.1, 2.4)), _mat(WOOD), Vector3(0, 0.85, z))
		for x in [-5.6, 0.0, 5.6]:
			for dz in [-1.0, 1.0]:
				_mesh(_cylinder(0.06, 0.8), _mat(WOOD), Vector3(x, 0.4, z + dz))
		for x in [-4.0, -1.5, 1.5, 4.0]:
			_mesh(_cylinder(0.05, 0.25), _mat(Color(0.9, 0.88, 0.8)), Vector3(x, 1.0, z + 1.0))
	_light(Vector3(0, 4, -210), Color(1, 0.85, 0.7), 1.5, 14.0)
	_light(Vector3(0, 4, -236), Color(1, 0.85, 0.7), 1.5, 14.0)

	potion = Node3D.new()
	potion.position = Vector3(0, 0, -240)
	add_child(potion)
	_mesh(_sphere(0.28), _mat(GREEN, 2.0), Vector3(0, 0.3, 0), potion)
	_mesh(_cylinder(0.08, 0.3), _mat(GREEN, 2.0), Vector3(0, 0.65, 0), potion)
	_light(Vector3(0, 0.6, 0), GREEN, 1.5, 5.0, potion)

	portal = Node3D.new()
	portal.position = Vector3(0, 2.7, -257)
	add_child(portal)
	var portal_ring := _mesh(_ring_mesh(2.5, 0.25), _mat(YELLOW, 2.0), Vector3.ZERO, portal)
	portal_ring.rotation_degrees.x = 90
	var glow := StandardMaterial3D.new()
	glow.albedo_color = Color(1.0, 0.9, 0.4, 0.45)
	glow.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	glow.emission_enabled = true
	glow.emission = YELLOW
	glow.emission_energy_multiplier = 0.8
	var disc := _mesh(_cylinder(2.3, 0.05), glow, Vector3.ZERO, portal)
	disc.rotation_degrees.x = 90
	_light(Vector3(0, 0, 1.0), YELLOW, 2.0, 9.0, portal)


# ------------------------------------------------------- game actions ----

## Put the white marker over a target (null hides it).
func mark(target: Node3D, height := 3.0) -> void:
	_marker_target = target
	_marker_height = height
	_marker.visible = target != null


## A spell leaves the wand. It bends toward the troll if the troll is roughly ahead.
func spawn_bolt(origin: Vector3, direction: Vector3) -> void:
	if troll_hp > 0:
		var to_troll := troll.global_position + Vector3.UP * 1.8 - origin
		if direction.angle_to(to_troll) < deg_to_rad(30.0):
			direction = to_troll.normalized()
	var bolt := _mesh(_sphere(0.2), _mat(Color(0.75, 0.95, 1.0), 4.0), origin)
	bolt.set_meta("velocity", direction * 32.0)
	bolt.set_meta("life", 1.4)
	_light(Vector3.ZERO, Color(0.7, 0.9, 1.0), 2.0, 4.0, bolt)
	_bolts.append(bolt)


func kill_troll() -> void:
	if troll == null:
		return
	troll_hp = 0
	var shrink := create_tween()
	shrink.tween_property(troll, "scale", Vector3(0.05, 0.05, 0.05), 0.6)
	shrink.tween_callback(troll.queue_free)
	var lower := create_tween()
	lower.tween_property(_gate, "position:y", -3.2, 1.2)
	troll = null
	troll_died.emit()


func take_broom() -> void:
	broom_item.visible = false


## Light ring i blue and keep the others grey.
func light_ring(i: int) -> void:
	for k in _ring_mats.size():
		var lit := k == i
		_ring_mats[k].albedo_color = BLUE if lit else DIM
		_ring_mats[k].emission_enabled = lit
		_ring_mats[k].emission = BLUE
		_ring_mats[k].emission_energy_multiplier = 1.8


func ring_hit(i: int, point: Vector3) -> bool:
	return point.distance_to(rings[i].global_position) < RING_RADIUS - 0.2


func pass_ring(i: int) -> void:
	rings[i].visible = false
	if i == rings.size() - 1 and _sky_wall:
		_sky_wall.queue_free()
		_sky_wall = null


func on_platform(point: Vector3) -> bool:
	return absf(point.x) < 7.0 and point.z < -173.0 and point.z > -185.0 and point.y < 4.0


## A bright puff of colour at a spot: used for the curse and the potion.
func puff(at: Vector3, color: Color) -> void:
	var material := _mat(color, 3.0)
	material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	var ball := _mesh(_sphere(0.5), material, at)
	var grow := create_tween()
	grow.set_parallel(true)
	grow.tween_property(ball, "scale", Vector3(5, 5, 5), 0.8)
	grow.tween_property(material, "albedo_color:a", 0.0, 0.8)
	grow.chain().tween_callback(ball.queue_free)


func drink_potion() -> void:
	potion.visible = false


func _physics_process(delta: float) -> void:
	_time += delta
	if troll:
		# Pace from side to side across the hall.
		troll.position.x = sin(_time * 0.7) * 5.0
		troll.rotation.y = 0.0
		if _troll_flash > 0.0:
			_troll_flash -= delta
			_troll_body_mat.albedo_color = Color(1, 0.3, 0.3) if _troll_flash > 0.0 else GREEN
	for bolt in _bolts.duplicate():
		var life: float = bolt.get_meta("life") - delta
		bolt.set_meta("life", life)
		var velocity: Vector3 = bolt.get_meta("velocity")
		bolt.position += velocity * delta
		var hit: bool = troll != null and bolt.position.distance_to(troll.global_position + Vector3.UP * 1.8) < 1.9
		if hit:
			troll_hp -= 1
			_troll_flash = 0.25
			puff(bolt.position, Color(0.7, 0.9, 1.0))
			if troll_hp <= 0:
				kill_troll()
		if hit or life <= 0.0:
			_bolts.erase(bolt)
			bolt.queue_free()
	broom_item.rotation.y += delta * 1.2
	potion.position.y = sin(_time * 2.5) * 0.08
	if _marker_target and is_instance_valid(_marker_target):
		_marker.global_position = _marker_target.global_position + Vector3(0, _marker_height + sin(_time * 3.0) * 0.25, 0)
	elif _marker.visible:
		_marker.visible = false
