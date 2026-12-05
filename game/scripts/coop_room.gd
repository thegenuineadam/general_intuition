extends Node3D
## The co-op castle: two halls with a thick wall between them. The wall has one
## coloured gate per witch. A gate is open only while someone stands on the
## plate that holds it, so the witches must take turns holding each other's gates.
##
## The chain (for N witches, numbered 0 = red, 1 = blue, 2 = yellow, 3 = purple):
##   1. Witch 0 stands on her plate in the front hall. That opens gate 1.
##   2. Witch 1 walks through gate 1 and stands on her plate in the back hall.
##      That opens gate 2 (or gate 0, if there are only two witches).
##   3. Each next witch does the same, and the last one opens gate 0.
##   4. Witch 0 walks through gate 0 and stands on a second plate of her colour.
##   5. When every witch stands on her plate in the back hall for 3 seconds,
##      the exit portal blazes up: the team wins.
## Gates are real walls (they never hurt anyone) and never close on someone
## standing in the doorway.

const Look = preload("res://scripts/look.gd")

const COLORS := [
	Color(0.85, 0.12, 0.1),   # red
	Color(0.12, 0.35, 0.95),  # blue
	Color(0.95, 0.78, 0.08),  # yellow
	Color(0.55, 0.18, 0.85),  # purple
]
const STONE := Color(0.6, 0.57, 0.53)
const DARK_STONE := Color(0.38, 0.36, 0.35)
const WOOD := Color(0.5, 0.36, 0.22)
const GATE_SPACING := 6.0
const GATE_WIDTH := 4.0
const GATE_HEIGHT := 4.0
const WALL_HEIGHT := 5.5
const FRONT_DEPTH := 22.0          # the front hall runs from z = 0 to z = +22
const BACK_DEPTH := 26.0           # the back hall runs from z = 0 to z = -26
const PLATE_RADIUS := 1.5
const PLATE_Z_FRONT := 9.0
const PLATE_Z_BACK := -10.0
const HOLD_SECONDS := 3.0          # everybody on a plate this long wins

var count := 2
var plate_front: Node3D            # witch 0's first plate, in the front hall
var plate_back: Array[Node3D] = [] # one plate per witch, in the back hall
var gates: Array[Node3D] = []      # one gate per witch
var gate_open: Array[bool] = []
var plate_front_pressed := false
var plate_back_pressed: Array[bool] = []
var hold := 0.0                    # seconds everybody has been on a plate
var won := false

var _lit := {}                     # Node3D -> true for plates and gates to glow
var _gate_slide: Array[float] = [] # 0 = closed, 1 = fully open (sunk into the floor)
var _gate_bodies: Array[StaticBody3D] = []
var _gate_shapes: Array[CollisionShape3D] = []
var _markers: Array[Node3D] = []
var _marker_targets: Array = []
var _portal_disc: MeshInstance3D
var _portal_material: StandardMaterial3D
var _portal_light: OmniLight3D
var _time := 0.0


## Build the whole room for this many witches (2 to 4).
func build(witches: int) -> void:
	count = witches
	add_child(Look.environment())
	for k in count:
		gate_open.append(false)
		plate_back_pressed.append(false)
		_gate_slide.append(0.0)
	_build_halls()
	_build_gates()
	_build_plates()
	_build_portal()
	_build_torches()


## The x position of witch k's gate, plate and starting spot.
func lane_x(k: int) -> float:
	return (k - (count - 1) / 2.0) * GATE_SPACING


## Half the width of the halls.
func half_width() -> float:
	return count * GATE_SPACING / 2.0 + 4.0


## Where witch k starts: in the front hall, facing the wall.
func start_spot(k: int) -> Vector3:
	return Vector3(lane_x(k), 0.2, 15.0)


## True once a hero has gone through the wall into the back hall.
func in_back(hero: Node3D) -> bool:
	return hero.global_position.z < -0.6


## Which witch's plate holds gate k open.
func holder_of(k: int) -> int:
	return count - 1 if k == 0 else k - 1


# ------------------------------------------------------------- building ----

func _mat(color: Color) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_color = color
	m.roughness = 0.85
	return m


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


## A solid block with a collision box and a mesh, as one static body.
func _block(center: Vector3, size: Vector3, material: Material) -> StaticBody3D:
	var body := StaticBody3D.new()
	body.position = center
	var shape := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = size
	shape.shape = box
	body.add_child(shape)
	var mesh := BoxMesh.new()
	mesh.size = size
	_mesh(mesh, material, Vector3.ZERO, body)
	add_child(body)
	return body


## Floors and outer walls of both halls, and the wall between them (with gaps for the gates).
func _build_halls() -> void:
	var w := half_width()
	var stone_wall := Look.stone(DARK_STONE, Vector2(1.2, 0.5), Vector2(1.6, 1.6))
	# Floors: flagstones in front, wooden planks behind.
	_block(Vector3(0, -0.5, FRONT_DEPTH / 2.0), Vector3(w * 2.0, 1.0, FRONT_DEPTH), Look.stone(STONE, Vector2(0.9, 0.45), Vector2(1.6, 1.6)))
	_block(Vector3(0, -0.5, -BACK_DEPTH / 2.0), Vector3(w * 2.0, 1.0, BACK_DEPTH), Look.planks(WOOD))
	# Outer walls.
	_block(Vector3(-w - 0.5, WALL_HEIGHT / 2.0, -2.0), Vector3(1.0, WALL_HEIGHT, FRONT_DEPTH + BACK_DEPTH + 2.0), stone_wall)
	_block(Vector3(w + 0.5, WALL_HEIGHT / 2.0, -2.0), Vector3(1.0, WALL_HEIGHT, FRONT_DEPTH + BACK_DEPTH + 2.0), stone_wall)
	_block(Vector3(0, WALL_HEIGHT / 2.0, FRONT_DEPTH + 0.5), Vector3(w * 2.0 + 2.0, WALL_HEIGHT, 1.0), stone_wall)
	_block(Vector3(0, WALL_HEIGHT / 2.0, -BACK_DEPTH - 0.5), Vector3(w * 2.0 + 2.0, WALL_HEIGHT, 1.0), stone_wall)
	# The middle wall: pieces between the gate gaps, and a lintel over each gap.
	var edges: Array[float] = [-w]
	for k in count:
		edges.append(lane_x(k) - GATE_WIDTH / 2.0)
		edges.append(lane_x(k) + GATE_WIDTH / 2.0)
	edges.append(w)
	for p in range(0, edges.size(), 2):
		var width: float = edges[p + 1] - edges[p]
		if width > 0.05:
			_block(Vector3((edges[p] + edges[p + 1]) / 2.0, WALL_HEIGHT / 2.0, 0), Vector3(width, WALL_HEIGHT, 1.2), stone_wall)
	for k in count:
		var lintel := Vector3(GATE_WIDTH, WALL_HEIGHT - GATE_HEIGHT, 1.2)
		_block(Vector3(lane_x(k), GATE_HEIGHT + lintel.y / 2.0, 0), lintel, stone_wall)
	# Low ceiling-free hall: an invisible lid so nobody jumps out.
	var lid := StaticBody3D.new()
	lid.position = Vector3(0, WALL_HEIGHT + 6.0, -2.0)
	var lid_shape := CollisionShape3D.new()
	var lid_box := BoxShape3D.new()
	lid_box.size = Vector3(w * 2.0, 1.0, FRONT_DEPTH + BACK_DEPTH)
	lid_shape.shape = lid_box
	lid.add_child(lid_shape)
	add_child(lid)


## One coloured gate per witch: a slab that sinks into the floor when opened.
func _build_gates() -> void:
	for k in count:
		var body := StaticBody3D.new()
		body.position = Vector3(lane_x(k), GATE_HEIGHT / 2.0, 0)
		var shape := CollisionShape3D.new()
		var box := BoxShape3D.new()
		box.size = Vector3(GATE_WIDTH, GATE_HEIGHT, 0.7)
		shape.shape = box
		body.add_child(shape)
		var mesh := BoxMesh.new()
		mesh.size = box.size
		var material := _mat(COLORS[k].darkened(0.3))
		_mesh(mesh, material, Vector3.ZERO, body)
		add_child(body)
		gates.append(body)
		_gate_bodies.append(body)
		_gate_shapes.append(shape)


## The coloured pressure plates: one in the front hall for witch 0, and one
## per witch in the back hall (the same lane as that witch's gate).
func _build_plates() -> void:
	plate_front = _make_plate(0, Vector3(lane_x(0), 0, PLATE_Z_FRONT))
	for k in count:
		plate_back.append(_make_plate(k, Vector3(lane_x(k), 0, PLATE_Z_BACK)))


func _make_plate(k: int, spot: Vector3) -> Node3D:
	var plate := Node3D.new()
	plate.position = spot
	add_child(plate)
	# A dark stone rim, and the coloured disc inside it.
	_mesh(_cylinder(PLATE_RADIUS + 0.35, PLATE_RADIUS + 0.4, 0.08), Look.stone(DARK_STONE, Vector2(0.9, 0.45), Vector2(1.6, 1.6)), Vector3(0, 0.04, 0), plate)
	var disc := _mesh(_cylinder(PLATE_RADIUS, PLATE_RADIUS, 0.14), _mat(COLORS[k].darkened(0.2)), Vector3(0, 0.07, 0), plate)
	disc.name = "Disc"
	return plate


## The exit: a stone arch at the far end with a disc that blazes up when the team wins.
func _build_portal() -> void:
	var z := -BACK_DEPTH + 0.8
	var rim := Look.stone(DARK_STONE, Vector2(0.9, 0.45), Vector2(1.6, 1.6))
	_mesh(_cylinder(3.0, 3.0, 0.8), rim, Vector3(0, 3.0, z), null).rotation.x = PI / 2.0
	_portal_material = StandardMaterial3D.new()
	_portal_material.albedo_color = Color(0.25, 0.25, 0.3)
	_portal_material.emission_enabled = true
	_portal_material.emission = Color(1.0, 0.95, 0.8)
	_portal_material.emission_energy_multiplier = 0.0
	_portal_disc = _mesh(_cylinder(2.4, 2.4, 0.9), _portal_material, Vector3(0, 3.0, z + 0.05), null)
	_portal_disc.rotation.x = PI / 2.0
	_portal_light = OmniLight3D.new()
	_portal_light.light_color = Color(1.0, 0.92, 0.75)
	_portal_light.light_energy = 0.0
	_portal_light.omni_range = 14.0
	_portal_light.position = Vector3(0, 3.0, z + 3.0)
	add_child(_portal_light)


## Warm torches along the side walls, so the halls feel like a castle.
func _build_torches() -> void:
	var w := half_width()
	for side in [-1.0, 1.0]:
		for z in [16.0, 6.0, -8.0, -20.0]:
			var flame := _mesh(_cylinder(0.0, 0.2, 0.5), _flame_material(), Vector3(side * (w - 0.3), 3.2, z))
			flame.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			var lamp := OmniLight3D.new()
			lamp.light_color = Color(1.0, 0.62, 0.3)
			lamp.light_energy = 1.4
			lamp.omni_range = 9.0
			lamp.position = flame.position + Vector3(-side * 0.5, 0.2, 0)
			add_child(lamp)


func _flame_material() -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_color = Color(1.0, 0.55, 0.2)
	m.emission_enabled = true
	m.emission = Color(1.0, 0.5, 0.15)
	m.emission_energy_multiplier = 2.5
	return m


# -------------------------------------------------------------- markers ----

## One white marker per witch, seen only by that witch's camera (its own render layer).
func make_markers(witches: int) -> void:
	for i in witches:
		var marker := _mesh(_cylinder(0.45, 0.0, 0.9), _white(), Vector3.ZERO)
		marker.layers = 1 << (i + 1)
		marker.visible = false
		marker.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		_markers.append(marker)
		_marker_targets.append(null)


func _white() -> StandardMaterial3D:
	var m := _mat(Color(1, 1, 1))
	m.emission_enabled = true
	m.emission = Color(1, 1, 1)
	m.emission_energy_multiplier = 2.5
	return m


## Put witch i's marker over a plate or gate (null hides it).
func mark(i: int, target: Node3D) -> void:
	_marker_targets[i] = target
	_markers[i].visible = target != null


## Say which plates and gates are somebody's current target: only those glow.
func set_lit(targets: Array) -> void:
	_lit.clear()
	for target in targets:
		if target:
			_lit[target] = true


# ---------------------------------------------------------------- state ----

func _plate_pressed(plate: Node3D, heroes: Array) -> bool:
	for hero in heroes:
		var d := Vector2(hero.global_position.x - plate.global_position.x, hero.global_position.z - plate.global_position.z)
		if d.length() < PLATE_RADIUS and hero.global_position.y < 1.0:
			return true
	return false


## Is any hero standing in the doorway of gate k? (Then the gate stays open.)
func _doorway_busy(k: int, heroes: Array) -> bool:
	for hero in heroes:
		if absf(hero.global_position.x - lane_x(k)) < GATE_WIDTH / 2.0 + 0.4 and absf(hero.global_position.z) < 1.8:
			return true
	return false


## Which witches are standing on their own plate in the back hall.
func witches_on_plates() -> int:
	var n := 0
	for k in count:
		if plate_back_pressed[k]:
			n += 1
	return n


func _physics_process(delta: float) -> void:
	_time += delta
	var heroes := get_tree().get_nodes_in_group("coop_heroes")
	plate_front_pressed = _plate_pressed(plate_front, heroes)
	for k in count:
		plate_back_pressed[k] = _plate_pressed(plate_back[k], heroes)

	# Gates: open while their holder's plate is pressed (or someone is in the doorway).
	for k in count:
		var h := holder_of(k)
		var held: bool = plate_front_pressed if h == 0 else plate_back_pressed[h]
		gate_open[k] = held or _doorway_busy(k, heroes)
		var slide_target := 1.0 if gate_open[k] else 0.0
		_gate_slide[k] = move_toward(_gate_slide[k], slide_target, delta * 2.5)
		_gate_bodies[k].position.y = GATE_HEIGHT / 2.0 - _gate_slide[k] * (GATE_HEIGHT + 0.1)
		_gate_shapes[k].disabled = _gate_slide[k] > 0.5

	# Winning: everybody on a plate in the back hall, held for a few seconds.
	if not won:
		if witches_on_plates() == count:
			hold += delta
			if hold >= HOLD_SECONDS:
				won = true
				for k in count:
					Look.burst(self, plate_back[k].global_position + Vector3.UP * 0.5, COLORS[k])
		else:
			hold = 0.0
	_update_looks()


## Glow and motion: lit targets glow, pressed plates sink, the portal fills up.
func _update_looks() -> void:
	var plates: Array[Node3D] = [plate_front]
	plates.append_array(plate_back)
	for plate in plates:
		var k := 0 if plate == plate_front else plate_back.find(plate)
		var pressed: bool = plate_front_pressed if plate == plate_front else plate_back_pressed[k]
		var disc: MeshInstance3D = plate.get_node("Disc")
		disc.position.y = 0.03 if pressed else 0.07
		_glow(disc.material_override, COLORS[k], 1.6 if _lit.has(plate) else (0.5 if pressed else 0.0))
	for k in count:
		var slab: MeshInstance3D = gates[k].get_child(1)
		_glow(slab.material_override, COLORS[k], 1.6 if _lit.has(gates[k]) else 0.0)
	var power := 1.0 if won else clampf(hold / HOLD_SECONDS, 0.0, 1.0) * 0.7
	_portal_material.emission_energy_multiplier = power * (3.0 + sin(_time * 4.0) * 0.4)
	_portal_light.light_energy = power * 3.0
	for i in _markers.size():
		var target = _marker_targets[i]
		if target and is_instance_valid(target):
			var height := 5.0 if gates.has(target) else 2.4
			_markers[i].global_position = target.global_position + Vector3(0, height + sin(_time * 3.0) * 0.2, 0)


func _glow(material: Material, color: Color, energy: float) -> void:
	var m := material as StandardMaterial3D
	m.emission_enabled = energy > 0.0
	m.emission = color
	m.emission_energy_multiplier = energy
