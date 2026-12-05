extends Node3D
## The duel arena: a round stone courtyard with pillars for cover and green
## potions at the edge. Wizards shoot spells at each other. A spell turns a
## wizard into a random animal (cat, frog or sheep) for a while. An animal
## turns back by drinking a green potion, or when the curse wears off.

signal cursed(target: Node3D, caster: Node3D, animal: int)
signal bonked(target: Node3D, caster: Node3D)
signal potion_drunk(drinker: Node3D)

const Look = preload("res://scripts/look.gd")
const Player = preload("res://scripts/player.gd")
const Backdrop = preload("res://scripts/backdrop.gd")

const RADIUS := 22.0
const STONE := Color(0.6, 0.57, 0.53)
const DARK_STONE := Color(0.38, 0.36, 0.35)
const GREEN := Color(0.2, 0.85, 0.25)
const CURSE_SECONDS := 12.0
const BONK_SECONDS := 3.0
const POTION_BACK_SECONDS := 6.0
const HIT_RADIUS := 1.2

var agents: Array[Node3D] = []      # every hero in the duel, set by duel.gd
var curse_left := {}                 # hero -> seconds of curse left
var potions: Array[Node3D] = []
var _potion_wait := {}               # potion -> seconds until it comes back
var _bolts: Array[Node3D] = []
var _markers: Array[Node3D] = []
var _marker_targets: Array = []
var _time := 0.0


func _ready() -> void:
	add_child(Look.environment())
	_build()
	_dress()
	add_child(Backdrop.build(Vector2(-30, -30), Vector2(30, 30), 0.0))


# ------------------------------------------------------------- building ----

func _mat(color: Color, glow := 0.0) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_color = color
	m.roughness = 0.9
	if glow > 0.0:
		m.emission_enabled = true
		m.emission = color
		m.emission_energy_multiplier = glow
	return m


## Shaded stone for the arena's stone colours, plain paint for the rest.
func _surface(color: Color) -> Material:
	if color in [STONE, DARK_STONE]:
		return Look.stone(color, Vector2(0.9, 0.45), Vector2(1.6, 1.6))
	return _mat(color)


func _mesh(mesh: Mesh, material: Material, pos: Vector3, parent: Node3D = null) -> MeshInstance3D:
	var instance := MeshInstance3D.new()
	instance.mesh = mesh
	instance.material_override = material
	instance.position = pos
	(parent if parent else self).add_child(instance)
	return instance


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


func _solid(pos: Vector3, shape: Shape3D, mesh: Mesh, color: Color) -> StaticBody3D:
	var body := StaticBody3D.new()
	body.position = pos
	var collision := CollisionShape3D.new()
	collision.shape = shape
	body.add_child(collision)
	_mesh(mesh, _surface(color), Vector3.ZERO, body)
	add_child(body)
	return body


func _build() -> void:
	# The round floor, with a ring of darker paving.
	var floor_shape := CylinderShape3D.new()
	floor_shape.radius = RADIUS + 2.0
	floor_shape.height = 1.0
	_solid(Vector3(0, -0.5, 0), floor_shape, _cylinder(RADIUS + 2.0, RADIUS + 2.0, 1.0), STONE)
	_mesh(_cylinder(9.0, 9.0, 0.02), _surface(DARK_STONE), Vector3(0, 0.01, 0))
	_mesh(_cylinder(8.4, 8.4, 0.03), _surface(STONE), Vector3(0, 0.02, 0))

	# The outer wall: 36 stone blocks in a ring, with towers between.
	for i in 36:
		var angle := TAU * i / 36.0
		var spot := Vector3(cos(angle), 0, sin(angle)) * (RADIUS + 0.8)
		var box := BoxShape3D.new()
		box.size = Vector3(1.2, 3.0, 4.2)
		var block := BoxMesh.new()
		block.size = box.size
		var wall := _solid(spot + Vector3(0, 1.5, 0), box, block, DARK_STONE)
		wall.rotation.y = -angle
	for i in 6:
		var angle := TAU * i / 6.0 + 0.26
		var spot := Vector3(cos(angle), 0, sin(angle)) * (RADIUS + 2.5)
		_mesh(_cylinder(1.8, 1.8, 9.0), _surface(DARK_STONE), spot + Vector3(0, 4.5, 0))
		_mesh(_cylinder(0.0, 2.3, 4.0), _mat(Color(0.26, 0.25, 0.3)), spot + Vector3(0, 11.0, 0))
	# Invisible wall high above the ring, so a jumping frog cannot leave.
	for i in 24:
		var angle := TAU * i / 24.0
		var box := BoxShape3D.new()
		box.size = Vector3(1, 30, 7)
		var body := StaticBody3D.new()
		body.position = Vector3(cos(angle), 0, sin(angle)) * (RADIUS + 0.6) + Vector3(0, 15, 0)
		body.rotation.y = -angle
		var collision := CollisionShape3D.new()
		collision.shape = box
		body.add_child(collision)
		add_child(body)

	# Pillars for cover, in two rings.
	for i in 6:
		var angle := TAU * i / 6.0
		var shape := CylinderShape3D.new()
		shape.radius = 0.9
		shape.height = 5.0
		_solid(Vector3(cos(angle), 0, sin(angle)) * 11.0 + Vector3(0, 2.5, 0), shape, _cylinder(0.9, 1.0, 5.0), STONE)
	# A fountain in the middle.
	var bowl := CylinderShape3D.new()
	bowl.radius = 2.6
	bowl.height = 0.8
	_solid(Vector3(0, 0.4, 0), bowl, _cylinder(2.6, 2.8, 0.8), DARK_STONE)
	_mesh(_cylinder(2.3, 2.3, 0.05), Look.water(0.9, 0.04), Vector3(0, 0.82, 0))
	_mesh(_cylinder(0.3, 0.4, 2.2), _surface(STONE), Vector3(0, 1.5, 0))

	# Four green potions near the wall, between the pillars.
	for i in 4:
		var angle := TAU * i / 4.0 + TAU / 8.0
		var potion := Node3D.new()
		potion.position = Vector3(cos(angle), 0, sin(angle)) * 17.0
		add_child(potion)
		_mesh(_sphere(0.32), _mat(GREEN, 2.0), Vector3(0, 0.45, 0), potion)
		_mesh(_cylinder(0.09, 0.09, 0.3), _mat(GREEN, 2.0), Vector3(0, 0.85, 0), potion)
		var lamp := OmniLight3D.new()
		lamp.light_color = GREEN
		lamp.light_energy = 1.2
		lamp.omni_range = 4.0
		lamp.position.y = 0.8
		potion.add_child(lamp)
		potions.append(potion)


## One marker per hero, seen only by that hero's camera (its own render layer),
## so each GI player sees only its own target marked.
func make_markers(count: int) -> void:
	for i in count:
		var cone := _cylinder(0.45, 0.0, 0.9)
		var marker := _mesh(cone, _mat(Color(1, 1, 1), 2.5), Vector3.ZERO)
		marker.layers = 1 << (i + 1)
		marker.visible = false
		_markers.append(marker)
		_marker_targets.append(null)


func mark(i: int, target: Node3D) -> void:
	_marker_targets[i] = target
	_markers[i].visible = target != null


## Wall torches, hanging banners in muted colours and warm candles round the
## fountain. Looks only: no collision.
func _dress() -> void:
	for i in 12:
		var angle := TAU * (i + 0.5) / 12.0
		var torch := Look.torch(1.6, 9.0)
		torch.position = Vector3(cos(angle), 0, sin(angle)) * (RADIUS - 0.35) + Vector3(0, 2.4, 0)
		torch.rotation.y = atan2(-cos(angle), -sin(angle))   # +Z of the torch points to the middle
		add_child(torch)
	var banner_colors := [Color(0.42, 0.25, 0.22), Color(0.3, 0.33, 0.34), Color(0.45, 0.38, 0.25), Color(0.33, 0.27, 0.3)]
	for i in 12:
		var angle := TAU * i / 12.0
		var banner := MeshInstance3D.new()
		var cloth := BoxMesh.new()
		cloth.size = Vector3(0.05, 2.4, 1.2)
		banner.mesh = cloth
		banner.material_override = _mat(banner_colors[i % banner_colors.size()])
		banner.position = Vector3(cos(angle), 0, sin(angle)) * (RADIUS - 0.2) + Vector3(0, 1.9, 0)
		banner.rotation.y = -angle
		add_child(banner)
	for i in 4:
		var angle := TAU * i / 4.0
		var candle := Look.candle()
		candle.position = Vector3(cos(angle), 0, sin(angle)) * 2.9 + Vector3(0, 0.8, 0)
		add_child(candle)


# ---------------------------------------------------------------- spells ----

func spawn_bolt(origin: Vector3, direction: Vector3, caster: Node3D) -> void:
	# Bend toward the nearest other hero who is roughly ahead (within 25 degrees).
	var best_angle := deg_to_rad(25.0)
	for hero in agents:
		if hero == caster:
			continue
		var to_hero: Vector3 = hero.global_position + Vector3.UP * 0.8 - origin
		var angle := direction.angle_to(to_hero)
		if angle < best_angle:
			best_angle = angle
			direction = to_hero.normalized()
	var bolt := _mesh(_sphere(0.22), _mat(Color(0.8, 0.95, 1.0), 4.0), origin)
	bolt.set_meta("velocity", direction * 30.0)
	bolt.set_meta("life", 1.3)
	bolt.set_meta("caster", caster)
	var lamp := OmniLight3D.new()
	lamp.light_color = Color(0.7, 0.9, 1.0)
	lamp.light_energy = 2.0
	lamp.omni_range = 4.0
	bolt.add_child(lamp)
	bolt.add_child(Look.sparkles(Color(0.8, 0.95, 1.0)))
	_bolts.append(bolt)


func curse(hero: Node3D, caster: Node3D) -> void:
	var animal: int = Player.ANIMALS[randi() % Player.ANIMALS.size()]
	puff(hero.global_position + Vector3.UP, Color(0.6, 0.2, 0.9))
	hero.set_form(animal)
	curse_left[hero] = CURSE_SECONDS
	cursed.emit(hero, caster, animal)


func lift_curse(hero: Node3D) -> void:
	puff(hero.global_position + Vector3.UP * 0.6, GREEN)
	hero.set_form(Player.Form.WIZARD)
	curse_left.erase(hero)


func puff(at: Vector3, color: Color) -> void:
	var material := _mat(color, 3.0)
	material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	var ball := _mesh(_sphere(0.5), material, at)
	Look.burst(self, at, color)
	var grow := create_tween()
	grow.set_parallel(true)
	grow.tween_property(ball, "scale", Vector3(4, 4, 4), 0.7)
	grow.tween_property(material, "albedo_color:a", 0.0, 0.7)
	grow.chain().tween_callback(ball.queue_free)


func _physics_process(delta: float) -> void:
	_time += delta
	for bolt in _bolts.duplicate():
		var life: float = bolt.get_meta("life") - delta
		bolt.set_meta("life", life)
		var velocity: Vector3 = bolt.get_meta("velocity")
		bolt.position += velocity * delta
		var caster: Node3D = bolt.get_meta("caster")
		var hit: Node3D = null
		for hero in agents:
			if hero != caster and bolt.position.distance_to(hero.global_position + Vector3.UP * 0.8) < HIT_RADIUS:
				hit = hero
				break
		if hit:
			if hit.is_animal():
				# Hitting an animal keeps it an animal a little longer.
				curse_left[hit] = curse_left.get(hit, 0.0) + BONK_SECONDS
				puff(bolt.position, Color(0.8, 0.95, 1.0))
				bonked.emit(hit, caster)
			else:
				curse(hit, caster)
		if hit or life <= 0.0:
			_bolts.erase(bolt)
			bolt.queue_free()

	# Curses wear off.
	for hero in curse_left.keys():
		curse_left[hero] -= delta
		if curse_left[hero] <= 0.0:
			lift_curse(hero)

	# Animals drink potions; a drunk potion comes back after a while.
	for potion in potions:
		if not potion.visible:
			_potion_wait[potion] -= delta
			if _potion_wait[potion] <= 0.0:
				potion.visible = true
			continue
		potion.position.y = sin(_time * 2.5 + potion.position.x) * 0.08
		for hero in agents:
			if hero.is_animal() and Vector2(hero.global_position.x, hero.global_position.z).distance_to(
					Vector2(potion.global_position.x, potion.global_position.z)) < 1.3:
				potion.visible = false
				_potion_wait[potion] = POTION_BACK_SECONDS
				lift_curse(hero)
				potion_drunk.emit(hero)
				break

	for i in _markers.size():
		var target = _marker_targets[i]
		if target and is_instance_valid(target):
			# Low over potions and animals, high over a standing wizard.
			var low: bool = (not target.has_method("is_animal")) or target.is_animal()
			var height := 1.6 if low else 3.0
			_markers[i].global_position = target.global_position + Vector3(0, height + sin(_time * 3.0) * 0.2, 0)
