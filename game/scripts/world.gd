extends Node3D
## Builds the story level out of simple shapes, and runs the things that move
## in it: the troll, spell bolts, the sky rings, torches, candles and the
## guide arrows.
##
## The route turns and climbs (x goes east, z goes south, y is up):
##   1. courtyard (start, heading north), yellow door in the EAST wall
##   2. passage that climbs a ramp east, to the troll hall on a raised terrace (floor 3 m)
##   3. iron gate in the terrace's south wall, a ramp DOWN to the pitch (floor 0 m)
##   4. red broom, then six blue rings that turn right, climb around a tower,
##      dive under a stone bridge, turn left and climb again
##   5. purple platform (the witch's curse: hero becomes a cat)
##   6. brown arched door in the pitch's east wall -> great hall: CLIMB the brown
##      wall to a hole, tunnel through the thick wall, jump a gap to a blue
##      lantern, CLIMB the wooden wall to the green potion
##   7. the ledge above: ramp up to a red lantern, then the yellow portal
##
## Colour rules, from GI's PROMPTS.md: everything GI is told to find has its
## own plain colour (yellow, green, red, blue, purple), the rest of the world
## is grey, brown or dull, and only the current target is lit up.
##
## Level bounding box: x -13 to 241, z -26 to 112, ground height 0
## (terrace 3, ledge 5.5, ceiling over the pitch 30).

signal troll_died

const Look = preload("res://scripts/look.gd")
const Backdrop = preload("res://scripts/backdrop.gd")
const Player = preload("res://scripts/player.gd")     # for the broom model and its axis

const STONE := Color(0.56, 0.54, 0.51)
const DARK_STONE := Color(0.36, 0.34, 0.33)
const GRASS := Color(0.24, 0.32, 0.22)
const WOOD := Color(0.42, 0.28, 0.16)
const IRON := Color(0.22, 0.22, 0.24)
const HALL_STONE := Color(0.42, 0.4, 0.38)
const HALL_WOOD := Color(0.36, 0.26, 0.18)
const TRELLIS := Color(0.5, 0.34, 0.2)
const PLATFORM := Color(0.42, 0.2, 0.55)
const YELLOW := Color(1.0, 0.82, 0.1)
const GREEN := Color(0.2, 0.85, 0.25)
const RED := Color(0.95, 0.15, 0.12)
const BLUE := Color(0.15, 0.45, 1.0)
const PURPLE := Color(0.6, 0.2, 0.9)
const DIM := Color(0.45, 0.45, 0.48)
const FIRE := Color(1.0, 0.5, 0.16)       # torch and candle flames: deep orange, never yellow
const PAINT := Color(1.0, 0.95, 0.82)     # the guide arrows

## Each ring: where it hangs. Its facing is worked out from the ring before it.
const RING_POINTS := [
	Vector3(58, 4, 27), Vector3(82, 7, 44), Vector3(96, 12, 66),
	Vector3(118, 4.5, 80), Vector3(140, 7, 66), Vector3(150, 11, 42),
]
const RING_RADIUS := 3.2
const BROOM_SPOT := Vector3(38, 0, 25)
const POTION_SPOT := Vector3(227, 5.5, 22)
const HOLE_WALL_X := 190.0          # the thick wall with the hole: x 190 to 193
const HOLE_BOTTOM := 2.8            # height of the hole's floor
const GAP_X0 := 204.0               # the gap in room 2's floor
const GAP_X1 := 208.0
const LANTERN_GAP_X := 215.0
const LANTERN_TOP := Vector3(237.0, 8.5, 26.8)

var arch: Node3D
var troll: Node3D
var troll_hp := 1
var broom_item: Node3D
var rings: Array[Node3D] = []
var platform: Node3D
var witch: Node3D
var potion: Node3D
var portal: Node3D
var hall_door: Node3D
var hole: Node3D
var lantern_gap: Node3D
var lantern_top: Node3D
var _lanterns: Array[Node3D] = []
var _wall_paint: Node3D

var _troll_body_mat: StandardMaterial3D
var _troll_flash := 0.0
var _gates := {}              # name -> {"body": StaticBody3D, "closed_y": float, "open_y": float, "tween": Tween}
var _sky_walls: Array[StaticBody3D] = []
var _ring_mats: Array[StandardMaterial3D] = []
var _marker: Node3D
var _marker_target: Node3D
var _marker_height := 3.0
var _bolts: Array[Node3D] = []
var _time := 0.0
var _flames: Array[Dictionary] = []     # torches and candles that flicker
var _candles: Array[Node3D] = []
var _crenels: Array[Transform3D] = []   # wall-top blocks, drawn as one batch
var _guides: Node3D                     # the current stage's arrows and breadcrumbs
var _crumbs: Array[MeshInstance3D] = []
var _big_arrow: Node3D
var _ledge_parapet: MeshInstance3D


func _ready() -> void:
	add_child(Look.environment())
	# Hills, a lake, pine forest and a far castle around the whole route (no collision).
	add_child(Backdrop.build(Vector2(-13, -26), Vector2(241, 112), 0.0))
	_guides = Node3D.new()
	add_child(_guides)
	_build_courtyard()
	_build_passage_and_troll_hall()
	_build_pitch()
	# Real 3D grass blades that sway in the wind, over the whole pitch (no collision).
	add_child(Look.grass_field(Vector2(10, -4), Vector2(170, 110), 0.0))
	_build_table_hall()
	_finish_crenels()
	_marker = _mesh(_cone(0.45, 0.9), _mat(Color(1, 1, 1), 2.5), Vector3.ZERO)
	_marker.rotation_degrees.x = 180
	_build_big_arrow()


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


## The look for a solid surface: shaded stone, grass or planks for the main
## colours, plain paint for the rest.
func _surface(color: Color) -> Material:
	if color == GRASS:
		return Look.grass(color)
	if color in [HALL_WOOD, TRELLIS]:
		return Look.planks(color)
	if color in [STONE, DARK_STONE, HALL_STONE]:
		return Look.stone(color)
	if color == PLATFORM:
		return Look.stone(color, Vector2(1.2, 0.5), Vector2(2.0, 2.0))
	return _mat(color)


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
	m.radial_segments = 12
	m.rings = 6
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
		_mesh(_box_mesh(size), _surface(color), Vector3.ZERO, body)
	add_child(body)
	return body


## A box given by its two corners (min and max), which is easier to read.
func _slab(min_corner: Vector3, max_corner: Vector3, color: Color, show := true) -> StaticBody3D:
	return _block((min_corner + max_corner) / 2.0, max_corner - min_corner, color, show)


## A wall along x or z (thickness 1), from a to b on the ground plane.
## It starts at height y0 and is h tall. With crenels it gets battlements on top.
func _wall(a: Vector2, b: Vector2, y0: float, h: float, color := DARK_STONE, crenels := true) -> void:
	var mid := (a + b) / 2.0
	var length := a.distance_to(b)
	if length < 0.05:
		return
	var along_x := absf(a.y - b.y) < 0.01
	var size := Vector3(length, h, 1.0) if along_x else Vector3(1.0, h, length)
	_block(Vector3(mid.x, y0 + h / 2.0, mid.y), size, color)
	if crenels:
		_add_crenels(a, b, y0 + h)


## A wall with a doorway cut into it. gap_at is the doorway's centre (x or z),
## gap_w its width and gap_h its height above y0. The wall above the doorway
## is solid, so the gate can slide up into it.
func _wall_with_door(a: Vector2, b: Vector2, y0: float, h: float, gap_at: float, gap_w: float, gap_h: float, color := DARK_STONE) -> void:
	var along_x := absf(a.y - b.y) < 0.01
	var lo := minf(a.x, b.x) if along_x else minf(a.y, b.y)
	var hi := maxf(a.x, b.x) if along_x else maxf(a.y, b.y)
	var fixed := a.y if along_x else a.x
	var g0 := gap_at - gap_w / 2.0
	var g1 := gap_at + gap_w / 2.0
	var pieces := [[lo, g0], [g1, hi]]
	for piece in pieces:
		var p0: float = piece[0]
		var p1: float = piece[1]
		if along_x:
			_wall(Vector2(p0, fixed), Vector2(p1, fixed), y0, h, color)
		else:
			_wall(Vector2(fixed, p0), Vector2(fixed, p1), y0, h, color)
	# The lintel over the door.
	var lintel_h := h - gap_h
	var centre := Vector3(gap_at, y0 + gap_h + lintel_h / 2.0, fixed) if along_x else Vector3(fixed, y0 + gap_h + lintel_h / 2.0, gap_at)
	var lintel_size := Vector3(gap_w, lintel_h, 1.0) if along_x else Vector3(1.0, lintel_h, gap_w)
	_block(centre, lintel_size, color)


## A sliding wall block in a doorway. It slides up into the wall above the
## door when open, and drops to the floor when closed. When closed it looks
## exactly like the plain stone wall around it (no bars, no door shape), so
## nothing looks like a way through. Use open_gate(name) and close_gate(name).
func _gate(gate_name: String, centre: Vector3, along_x: bool, width: float, height: float, start_closed: bool) -> void:
	var size := Vector3(width, height, 1.0) if along_x else Vector3(1.0, height, width)
	var body := StaticBody3D.new()
	var shape := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = size
	shape.shape = box
	body.add_child(shape)
	_mesh(_box_mesh(size), _surface(DARK_STONE), Vector3.ZERO, body)
	var closed_y := centre.y + height / 2.0
	var open_y := closed_y + height + 0.2
	body.position = Vector3(centre.x, closed_y if start_closed else open_y, centre.z)
	add_child(body)
	_gates[gate_name] = {"body": body, "closed_y": closed_y, "open_y": open_y, "tween": null}


func open_gate(gate_name: String, instant := false) -> void:
	_move_gate(gate_name, false, instant)


func close_gate(gate_name: String, instant := false) -> void:
	_move_gate(gate_name, true, instant)


func _move_gate(gate_name: String, closed: bool, instant: bool) -> void:
	var g: Dictionary = _gates[gate_name]
	if g["tween"] != null and g["tween"].is_valid():
		g["tween"].kill()
	var body: Node3D = g["body"]
	var to_y: float = g["closed_y"] if closed else g["open_y"]
	if instant:
		body.position.y = to_y
		return
	var slide := create_tween()
	slide.tween_property(body, "position:y", to_y, 1.0 if closed else 1.4)
	g["tween"] = slide


## A solid round tower with a cone roof. The walls and the tower both block you
## (the old towers were pictures only: you and the camera walked straight into
## them, which showed up as grey slanted walls that vanished when you passed).
func _tower(pos: Vector3, radius: float, tall: float) -> void:
	var body := StaticBody3D.new()
	body.position = pos + Vector3(0, tall / 2.0, 0)
	var shape := CollisionShape3D.new()
	var cyl := CylinderShape3D.new()
	cyl.radius = radius
	cyl.height = tall
	shape.shape = cyl
	body.add_child(shape)
	_mesh(_cylinder(radius, tall), _surface(DARK_STONE), Vector3.ZERO, body)
	add_child(body)
	_mesh(_cone(radius * 1.25, radius * 2.4), _mat(Color(0.26, 0.25, 0.3)), pos + Vector3(0, tall + radius * 1.2, 0))


func _light(pos: Vector3, color: Color, energy: float, reach: float, parent: Node3D = null) -> OmniLight3D:
	var lamp := OmniLight3D.new()
	lamp.light_color = color
	lamp.light_energy = energy
	lamp.omni_range = reach
	lamp.position = pos
	if parent:
		parent.add_child(lamp)
	else:
		add_child(lamp)
	return lamp


## A ramp: its top surface runs from point a to point b (both on the surface),
## width wide. Works in any horizontal direction.
func _ramp(a: Vector3, b: Vector3, width: float, color: Color) -> void:
	var dir := (b - a).normalized()
	var length := a.distance_to(b)
	var tilt := Basis.looking_at(dir, Vector3.UP)
	var body := StaticBody3D.new()
	body.transform = Transform3D(tilt, (a + b) / 2.0 - tilt.y * 0.5)
	var shape := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(width, 1.0, length)
	shape.shape = box
	body.add_child(shape)
	_mesh(_box_mesh(box.size), _surface(color), Vector3.ZERO, body)
	add_child(body)


# ----------------------------------------------------- the cosy details ----

## Battlements: little blocks along a wall top. They are collected and drawn
## as one batch (see _finish_crenels), and have no collision.
func _add_crenels(a: Vector2, b: Vector2, top: float) -> void:
	var length := a.distance_to(b)
	var along := (b - a).normalized()
	var turn := Basis(Vector3.UP, atan2(-along.y, along.x))
	var n := int(length / 2.0)
	for i in n:
		var p := a + along * (1.0 + i * 2.0)
		if p.distance_to(b) < 0.8:
			continue
		_crenels.append(Transform3D(turn, Vector3(p.x, top + 0.45, p.y)))


## Draw every battlement block in one go.
func _finish_crenels() -> void:
	var batch := MultiMesh.new()
	batch.transform_format = MultiMesh.TRANSFORM_3D
	batch.mesh = _box_mesh(Vector3(1.0, 0.9, 1.05))
	batch.instance_count = _crenels.size()
	for i in _crenels.size():
		batch.set_instance_transform(i, _crenels[i])
	var holder := MultiMeshInstance3D.new()
	holder.multimesh = batch
	holder.material_override = _surface(DARK_STONE)
	add_child(holder)


## A wall torch with a small warm flame and a flickering light. 'into_room' is
## the direction the torch faces (away from its wall). Kept dim and orange so
## it is not mistaken for the yellow door or portal.
func _torch(pos: Vector3, into_room: Vector3) -> void:
	var holder := Node3D.new()
	holder.position = pos
	add_child(holder)
	_mesh(_box_mesh(Vector3(0.18, 0.18, 0.3)), _mat(IRON), into_room * -0.1, holder)
	var stick := _mesh(_cylinder(0.06, 0.7), _mat(Color(0.25, 0.17, 0.1)), into_room * 0.2 + Vector3(0, 0.15, 0), holder)
	stick.rotation_degrees = Vector3(into_room.z * -15.0, 0, into_room.x * 15.0)
	var flame := _mesh(_cone(0.1, 0.34), _flame_material(), into_room * 0.3 + Vector3(0, 0.62, 0), holder)
	var lamp := _light(into_room * 0.5 + Vector3(0, 0.7, 0), Color(1.0, 0.55, 0.25), 0.7, 6.0, holder)
	_flames.append({"light": lamp, "mesh": flame, "base": 0.7, "phase": randf() * 6.28})


func _flame_material() -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.albedo_color = FIRE
	m.emission_enabled = true
	m.emission = FIRE
	m.emission_energy_multiplier = 1.0
	return m


## A floating candle for the great hall: wax, a tiny flame, and a bob.
func _candle(pos: Vector3, with_light: bool) -> void:
	var holder := Node3D.new()
	holder.position = pos
	holder.set_meta("base_y", pos.y)
	holder.set_meta("phase", randf() * 6.28)
	add_child(holder)
	_mesh(_cylinder(0.06, 0.34), _mat(Color(0.85, 0.82, 0.74)), Vector3.ZERO, holder)
	var flame := _mesh(_sphere(0.06), _flame_material(), Vector3(0, 0.26, 0), holder)
	if with_light:
		var lamp := _light(Vector3(0, 0.4, 0), Color(1.0, 0.6, 0.3), 0.5, 5.0, holder)
		_flames.append({"light": lamp, "mesh": flame, "base": 0.5, "phase": randf() * 6.28})
	_candles.append(holder)


# --------------------------------------------------------------- level ----

## 1. Courtyard: x -10 to 10, z -24 to 14. You start at the south end facing
## north; the yellow door is in the east wall (turn right).
func _build_courtyard() -> void:
	_slab(Vector3(-10, -1, -24), Vector3(10, 0, 14), STONE)
	_wall(Vector2(-10, 14), Vector2(-10, -24), 0, 7)
	_wall(Vector2(-10, -24), Vector2(10, -24), 0, 7)
	_wall(Vector2(-10, 14), Vector2(10, 14), 0, 7)
	_wall_with_door(Vector2(10, -24), Vector2(10, 14), 0, 10, -14, 5.5, 4.6)
	for spot in [Vector3(-10, 0, 14), Vector3(10, 0, 14), Vector3(-10, 0, -24), Vector3(10, 0, -24)]:
		_tower(spot, 2.4, 11.0)
	# The yellow door: a gold frame around the doorway in the east wall.
	arch = Node3D.new()
	arch.position = Vector3(10, 0, -14)
	arch.rotation_degrees.y = 90
	add_child(arch)
	var gold := _mat(YELLOW, 1.6)
	_mesh(_box_mesh(Vector3(0.45, 4.5, 1.2)), gold, Vector3(-2.4, 2.25, 0), arch)
	_mesh(_box_mesh(Vector3(0.45, 4.5, 1.2)), gold, Vector3(2.4, 2.25, 0), arch)
	_mesh(_box_mesh(Vector3(5.25, 0.45, 1.2)), gold, Vector3(0, 4.5, 0), arch)
	_light(Vector3(0, 2.5, -1.5), YELLOW, 1.5, 8.0, arch)
	_gate("door", Vector3(10, 0, -14), false, 5.5, 4.6, false)
	# Torches, away from the yellow door.
	for z in [8.0, -4.0, -20.0]:
		_torch(Vector3(-9.4, 2.6, z), Vector3(1, 0, 0))
	_torch(Vector3(9.4, 2.6, 7.0), Vector3(-1, 0, 0))
	_torch(Vector3(0, 2.6, 13.4), Vector3(0, 0, -1))


## 2 and 3. A passage that climbs east (x 10 to 26, floor 0 to 3 m), then the
## troll hall on the raised terrace (x 26 to 50, z -24 to -4, floor 3 m). The
## hall's iron gate is in its south wall, and a ramp leads down from it.
func _build_passage_and_troll_hall() -> void:
	_ramp(Vector3(10, 0, -14), Vector3(26, 3, -14), 8.0, HALL_STONE)
	_wall(Vector2(10, -18), Vector2(26, -18), -1, 10, DARK_STONE, false)
	_wall(Vector2(10, -10), Vector2(26, -10), -1, 10, DARK_STONE, false)
	_add_crenels(Vector2(10, -18), Vector2(26, -18), 9.0)
	_add_crenels(Vector2(10, -10), Vector2(26, -10), 9.0)
	_torch(Vector3(22, 3.6, -10.6), Vector3(0, 0, -1))
	# The terrace: a solid platform 3 m tall, with the hall walls on top.
	_slab(Vector3(26, 0, -24), Vector3(50, 3, -4), HALL_STONE)
	_wall_with_door(Vector2(26, -4), Vector2(26, -24), 3, 8, -14, 8.0, 5.0)
	_wall(Vector2(26, -24), Vector2(50, -24), 3, 8)
	_wall(Vector2(50, -24), Vector2(50, -4), 3, 8)
	_wall_with_door(Vector2(26, -4), Vector2(50, -4), 3, 10, 38, 6.0, 4.6)
	_gate("exit", Vector3(38, 3, -4), true, 6.0, 4.6, true)
	for corner in [Vector3(26, 3, -24), Vector3(50, 3, -24), Vector3(50, 3, -4), Vector3(26, 3, -4)]:
		_tower(corner, 1.9, 9.0)
	# The ramp down from the gate to the pitch, with low walls either side.
	_ramp(Vector3(38, 3, -3.5), Vector3(38, 0, 12), 6.0, HALL_STONE)
	for x in [34.5, 41.5]:
		_slab(Vector3(x - 0.5, -1, -4), Vector3(x + 0.5, 6.0, 12), DARK_STONE)
	# The hall's looks.
	_torch(Vector3(26.6, 5.6, -21.0), Vector3(1, 0, 0))
	_torch(Vector3(26.6, 5.6, -7.0), Vector3(1, 0, 0))
	_torch(Vector3(49.4, 5.6, -20), Vector3(-1, 0, 0))
	_torch(Vector3(49.4, 5.6, -8), Vector3(-1, 0, 0))
	_torch(Vector3(33, 5.6, -23.4), Vector3(0, 0, 1))
	_torch(Vector3(44, 5.6, -23.4), Vector3(0, 0, 1))
	# The troll paces across the hall (north-south).
	troll = AnimatableBody3D.new()
	troll.position = Vector3(40, 3, -14)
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
	_mesh(_sphere(0.6), _troll_body_mat, Vector3(0.1, 3.3, 0), troll)
	var arm := CapsuleMesh.new()
	arm.radius = 0.28
	arm.height = 1.8
	_mesh(arm, _troll_body_mat, Vector3(0, 1.9, -1.2), troll)
	_mesh(arm, _troll_body_mat, Vector3(0, 1.9, 1.2), troll)
	var club := _mesh(_cylinder(0.22, 2.0), _mat(WOOD), Vector3(-0.6, 1.6, 1.4), troll)
	club.rotation_degrees.z = 50
	_mesh(_sphere(0.09), _mat(Color(1, 1, 1), 2.0), Vector3(-0.62, 3.45, -0.22), troll)
	_mesh(_sphere(0.09), _mat(Color(1, 1, 1), 2.0), Vector3(-0.62, 3.45, 0.22), troll)
	# The troll faces west, toward the hero who comes in from the passage.
	troll.rotation.y = 0.0


## 4 and 5. The open pitch: x 10 to 170, z -4 to 110. The red broom at the
## bottom of the ramp, six blue rings that wind about, the purple platform.
func _build_pitch() -> void:
	_slab(Vector3(10, -1, -4), Vector3(170, 0, 110), GRASS)
	# Walls round the pitch: stone you can see (6 m, battlements), and an
	# invisible wall above it so a flyer cannot leave. Every wall is solid.
	_wall(Vector2(10, -4), Vector2(26, -4), 0, 6)
	_wall(Vector2(50, -4), Vector2(170, -4), 0, 6)
	_wall(Vector2(10, 110), Vector2(170, 110), 0, 6)
	_wall(Vector2(10, -4), Vector2(10, 110), 0, 6)
	_wall_with_door(Vector2(170, -4), Vector2(170, 110), 0, 10, 22, 5.5, 4.6)
	_slab(Vector3(9.5, 6, -4.5), Vector3(10.5, 30, 110.5), DIM, false)
	_slab(Vector3(10, 6, 109.5), Vector3(170.5, 30, 110.5), DIM, false)
	_slab(Vector3(10, 6, -4.5), Vector3(170.5, 30, -3.5), DIM, false)
	_slab(Vector3(169.5, 10, -4.5), Vector3(170.5, 30, 110.5), DIM, false)
	_slab(Vector3(10, 30, -4.5), Vector3(170.5, 31, 110.5), DIM, false)
	# Solid towers (decoration you cannot walk through), one beside a ring.
	for spot in [Vector3(104, 0, 66), Vector3(24, 0, 72), Vector3(150, 0, 96), Vector3(62, 0, 100), Vector3(18, 0, 0), Vector3(164, 0, 4)]:
		_tower(spot, 3.5 if spot.x == 104.0 else 3.0, 16.0 if spot.x == 104.0 else 10.0)
	# A stone bridge over ring 4: a slab on two pillars, ring hangs below it.
	_slab(Vector3(116, 8.0, 71), Vector3(122, 9.5, 91), STONE)
	_slab(Vector3(116, 0, 71), Vector3(122, 8.0, 74), DARK_STONE)
	_slab(Vector3(116, 0, 88), Vector3(122, 8.0, 91), DARK_STONE)
	# Torches along the pitch walls.
	for x in [40.0, 80.0, 120.0, 150.0]:
		_torch(Vector3(x, 3.2, -3.4), Vector3(0, 0, 1))
	for x in [30.0, 70.0, 110.0, 140.0]:
		_torch(Vector3(x, 3.2, 109.4), Vector3(0, 0, -1))
	for z in [20.0, 60.0, 95.0]:
		_torch(Vector3(10.6, 3.2, z), Vector3(1, 0, 0))
	for z in [-0.0, 45.0, 70.0, 100.0]:
		_torch(Vector3(169.4, 3.2, z), Vector3(-1, 0, 0))

	# The red broom on a stone stand, at the bottom of the ramp.
	_block(BROOM_SPOT + Vector3(0, 0.5, 0), Vector3(1.4, 1, 1.4), STONE)
	broom_item = Node3D.new()
	broom_item.position = BROOM_SPOT + Vector3(0, 1.6, 0)
	add_child(broom_item)
	# The Enchanted Broomstick model, laid flat along x and glowing all red:
	# GI is told to find the RED broom, so the colour matters more than the texture.
	var along := Player.BROOM_AXIS.normalized()
	var from := Basis(along, Vector3.BACK.cross(along), Vector3.BACK)
	var model: Node3D = Player.BROOM_MODEL.instantiate()
	model.basis = (Basis(Vector3.RIGHT, Vector3.UP, Vector3.BACK) * from.inverse()).scaled_local(Vector3.ONE * 2.1)
	model.position = -(model.basis * Vector3(-0.062, -0.145, -0.001))    # the model's centre
	for mesh in model.find_children("*", "MeshInstance3D", true, false):
		mesh.material_override = _mat(RED, 1.3)
	broom_item.add_child(model)
	_light(Vector3(0, 0.5, 0), RED, 1.2, 6.0, broom_item)

	# The rings. Each faces the way you fly in from the one before. Only the
	# next one is lit blue; the rest wait in grey.
	for i in RING_POINTS.size():
		var point: Vector3 = RING_POINTS[i]
		var before: Vector3 = BROOM_SPOT + Vector3(-12, 2, -4) if i == 0 else RING_POINTS[i - 1]
		var ring := Node3D.new()
		ring.position = point
		ring.rotation.y = atan2(point.x - before.x, point.z - before.z)
		add_child(ring)
		var material := _mat(DIM)
		var torus := _mesh(_ring_mesh(RING_RADIUS, 0.3), material, Vector3.ZERO, ring)
		torus.rotation_degrees.x = 90
		rings.append(ring)
		_ring_mats.append(material)
	# Until the last ring is flown, invisible walls keep the flyer off the platform.
	_sky_walls.append(_slab(Vector3(128, 0, 33.5), Vector3(170, 30, 34.5), DIM, false))
	_sky_walls.append(_slab(Vector3(127.5, 0, -4), Vector3(128.5, 30, 34), DIM, false))

	# The witch's purple platform.
	platform = Node3D.new()
	platform.position = Vector3(156, 0, 22)
	add_child(platform)
	_block(Vector3(156, 0.15, 22), Vector3(14, 0.3, 12), PLATFORM)
	witch = Node3D.new()
	witch.position = Vector3(160.5, 0.3, 24.5)
	witch.rotation_degrees.y = -90
	add_child(witch)
	var robe := CylinderMesh.new()
	robe.top_radius = 0.2
	robe.bottom_radius = 0.5
	robe.height = 1.5
	_mesh(robe, Look.vinyl(PURPLE, 0.3), Vector3(0, 0.75, 0), witch)
	_mesh(_sphere(0.22), Look.vinyl(Color(0.72, 0.82, 0.66)), Vector3(0, 1.7, 0), witch)
	_mesh(_cone(0.32, 0.8), Look.vinyl(PURPLE, 0.3), Vector3(0, 2.2, 0), witch)
	for x in [-0.08, 0.08]:
		_mesh(_sphere(0.05), Look.vinyl(Color(1, 1, 0.9), 1.5), Vector3(x, 1.74, -0.19), witch)   # glowing eyes

	# The brown arched door in the east wall, where the cat goes next. Its
	# marker spot and a gate that drops behind the cat.
	hall_door = Node3D.new()
	hall_door.position = Vector3(170, 0, 22)
	add_child(hall_door)
	_gate("hall", Vector3(170, 0, 22), false, 5.5, 4.6, false)
	for i in 9:   # wooden arch over the doorway (mesh only, sits in the corners)
		var ang := PI * float(i) / 8.0
		var piece := _mesh(_box_mesh(Vector3(0.4, 0.45, 1.3)), Look.planks(HALL_WOOD),
				Vector3(-0.0, 2.2 + sin(ang) * 2.5, cos(ang) * 2.75), hall_door)
		piece.rotation.x = -(ang - PI / 2.0) * -1.0
	for z in [-2.9, 2.9]:
		_mesh(_box_mesh(Vector3(1.2, 4.6, 0.5)), Look.planks(HALL_WOOD), Vector3(0, 2.3, z), hall_door)


## 6 to 9. The great hall: x 170 to 240, z 15 to 29. The cat climbs the brown
## wall to a hole (with a short tunnel through the thick wall), drops into the
## second room, jumps a gap to a blue lantern, then climbs the wooden wall to the
## green potion on the ledge. On the ledge the witch walks up a ramp to a red
## lantern, then the yellow portal.
func _build_table_hall() -> void:
	var h0 := HOLE_BOTTOM
	# Room 1 floor (x 170 to 190), room 2 floor in two pieces round the gap.
	_slab(Vector3(170, -1, 15), Vector3(190, 0, 29), HALL_WOOD)
	_slab(Vector3(193, -1, 15), Vector3(GAP_X0, 0, 29), HALL_WOOD)
	_slab(Vector3(GAP_X1, -1, 15), Vector3(240, 0, 29), HALL_WOOD)
	_wall(Vector2(170, 15), Vector2(240, 15), 0, 12)
	_wall(Vector2(170, 29), Vector2(240, 29), 0, 12)
	_wall(Vector2(240, 15), Vector2(240, 29), 0, 12)
	# The thick wall (x 190 to 193): stone either side, the climbable brown part
	# in the middle up to the hole's floor, then the hole itself.
	var x0 := HOLE_WALL_X
	var x1 := HOLE_WALL_X + 3.0
	_slab(Vector3(x0, 0, 15), Vector3(x1, 12, 20.8), HALL_STONE)
	_slab(Vector3(x0, 0, 23.2), Vector3(x1, 12, 29), HALL_STONE)
	_slab(Vector3(x0, h0, 20.8), Vector3(x1, 12, 21.3), HALL_STONE)
	_slab(Vector3(x0, h0, 22.7), Vector3(x1, 12, 23.2), HALL_STONE)
	_slab(Vector3(x0, h0 + 1.1, 21.3), Vector3(x1, 12, 22.7), HALL_STONE)
	var climb_wall := _slab(Vector3(x0, 0, 20.8), Vector3(x1, h0, 23.2), HALL_WOOD)
	climb_wall.add_to_group("climbable")
	for y in [0.5, 1.2, 1.9, 2.6]:   # wooden trellis bars on the face
		_mesh(_box_mesh(Vector3(0.14, 0.14, 2.3)), _surface(TRELLIS), Vector3(x0 - 0.05, y, 22))
	# The hole's warm outline (orange, not a target colour) and a dim glow inside.
	var rim := _mat(Color(1.0, 0.55, 0.2), 1.6)
	var fx := x0 - 0.06
	_mesh(_box_mesh(Vector3(0.12, 0.12, 1.6)), rim, Vector3(fx, h0 - 0.06, 22))
	_mesh(_box_mesh(Vector3(0.12, 0.12, 1.6)), rim, Vector3(fx, h0 + 1.16, 22))
	_mesh(_box_mesh(Vector3(0.12, 1.28, 0.12)), rim, Vector3(fx, h0 + 0.55, 21.24))
	_mesh(_box_mesh(Vector3(0.12, 1.28, 0.12)), rim, Vector3(fx, h0 + 0.55, 22.76))
	_light(Vector3(x0 + 1.5, h0 + 0.6, 22), Color(1.0, 0.6, 0.3), 1.0, 5.0)
	_light(Vector3(x0 - 1.5, h0 + 0.8, 22), Color(1.0, 0.6, 0.3), 1.2, 6.0)
	# Where the white marker floats: the middle of the hole.
	hole = Node3D.new()
	hole.position = Vector3(x0, h0 + 0.55, 22)
	add_child(hole)
	# Painted arrows climbing the wall face toward the hole.
	_wall_paint = Node3D.new()
	add_child(_wall_paint)
	var paint := StandardMaterial3D.new()
	paint.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	paint.cull_mode = BaseMaterial3D.CULL_DISABLED
	paint.albedo_color = Color(PAINT.r, PAINT.g, PAINT.b, 0.9)
	paint.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	for y in [0.9, 2.0]:
		var arrow := _mesh(_arrow_mesh(1.0, 0.9), paint, Vector3(x0 - 0.1, y, 22), _wall_paint)
		arrow.basis = Basis(Vector3(0, 0, 1), Vector3(-1, 0, 0), Vector3(0, -1, 0))
		arrow.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_wall_paint.visible = false
	# Room 1 and 2 candles and torches (warm light, no colours).
	for x in [176.0, 184.0, 199.0, 208.0, 218.0]:
		_torch(Vector3(x, 3.4, 15.6), Vector3(0, 0, 1))
		_torch(Vector3(x, 3.4, 28.4), Vector3(0, 0, -1))
	for x in [176.0, 184.0, 200.0, 212.0]:
		for k in 4:
			_candle(Vector3(x + randf_range(-1.5, 1.5), randf_range(3.2, 5.2), randf_range(16.5, 27.5)), k == 0)
	# The blue lantern across the gap.
	lantern_gap = _lantern(Vector3(LANTERN_GAP_X, 0, 22))
	# The wooden wall to the ledge: a solid block 5.5 m tall with a trellis.
	var climb := _slab(Vector3(224, 0, 15.5), Vector3(240, 5.5, 28.5), HALL_WOOD)
	climb.add_to_group("climbable")
	for y in [0.6, 1.8, 3.0, 4.2, 5.2]:
		_mesh(_box_mesh(Vector3(0.3, 0.18, 12.6)), _surface(TRELLIS), Vector3(223.85, y, 22))
	for z in [16.5, 18.5, 20.5, 22.5, 24.5, 26.5, 28.0]:
		_mesh(_box_mesh(Vector3(0.22, 5.4, 0.18)), _surface(TRELLIS), Vector3(223.9, 2.7, z))
	_ledge_parapet = _mesh(_box_mesh(Vector3(1, 1.4, 13)), _surface(STONE), Vector3(224.5, 5.5, 22))
	_ledge_parapet.scale = Vector3(1, 0.01, 1)
	_light(Vector3(228, 10, 22), Color(1, 0.8, 0.6), 1.0, 14.0)
	# The ramp up to the terrace on the ledge, and the red lantern on it.
	_ramp(Vector3(228.5, 5.5, 26.8), Vector3(234.0, 8.5, 26.8), 3.5, STONE)
	_slab(Vector3(234, 5.5, 25), Vector3(240, 8.5, 28.5), STONE)
	lantern_top = _lantern(Vector3(LANTERN_TOP.x, 8.5, LANTERN_TOP.z))

	# The green potion on the ledge. It is visible from below.
	potion = Node3D.new()
	potion.position = POTION_SPOT
	add_child(potion)
	_mesh(_sphere(0.28), _mat(GREEN, 2.0), Vector3(0, 0.3, 0), potion)
	_mesh(_cylinder(0.08, 0.3), _mat(GREEN, 2.0), Vector3(0, 0.65, 0), potion)
	_light(Vector3(0, 0.6, 0), GREEN, 1.5, 5.0, potion)

	portal = Node3D.new()
	portal.position = Vector3(237.5, 8.2, 22)
	portal.rotation_degrees.y = 90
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


## A lantern on a short post. It is grey until it is the current target, then
## it lights up in the colour given to light_lantern.
func _lantern(pos: Vector3) -> Node3D:
	var holder := Node3D.new()
	holder.position = pos
	add_child(holder)
	_mesh(_cylinder(0.12, 1.1), _mat(IRON), Vector3(0, 0.55, 0), holder)
	var glass := _mat(DIM)
	_mesh(_box_mesh(Vector3(0.7, 0.9, 0.7)), glass, Vector3(0, 1.55, 0), holder)
	holder.set_meta("glass", glass)
	_lanterns.append(holder)
	return holder


## Light one lantern in a colour and grey the other (null greys them all).
func light_lantern(which: Node3D, color: Color) -> void:
	for l in _lanterns:
		var glass: StandardMaterial3D = l.get_meta("glass")
		var lit: bool = l == which
		glass.albedo_color = color if lit else DIM
		glass.emission_enabled = lit
		glass.emission = color
		glass.emission_energy_multiplier = 1.8


## Show or hide the painted arrows up the climbing wall.
func show_wall_arrows(on: bool) -> void:
	_wall_paint.visible = on


## Hide the yellow door's frame once the hero is through (it becomes plain wall).
func hide_yellow_door() -> void:
	arch.visible = false


## Hide the brown door's wooden arch once the hero is through.
func hide_brown_door() -> void:
	for child in hall_door.get_children():
		child.visible = false


# ------------------------------------------------------------- guides ----

## One flat arrow (pointing -z), lying on the ground.
func _arrow_mesh(length: float, width: float) -> ArrayMesh:
	var s := width * 0.17
	var h := width * 0.5
	var tail := length / 2.0
	var neck := -length * 0.1
	var tip := -length / 2.0
	var tris := [
		[Vector2(-s, tail), Vector2(s, tail), Vector2(s, neck)],
		[Vector2(-s, tail), Vector2(s, neck), Vector2(-s, neck)],
		[Vector2(-h, neck), Vector2(h, neck), Vector2(0, tip)],
	]
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	for tri in tris:
		for p in tri:
			st.set_normal(Vector3.UP)
			st.add_vertex(Vector3(p.x, 0, p.y))
	return st.commit()


## Remove every guide arrow and breadcrumb (and the big troll arrow).
func clear_guides() -> void:
	for child in _guides.get_children():
		child.queue_free()
	_crumbs.clear()
	if _big_arrow:
		_big_arrow.visible = false


## Paint arrows on the ground along a route. 'points' are floor points (the
## y is the floor height). Arrows are spaced every few metres and point onward.
func show_path(points: Array, spacing := 3.4) -> void:
	clear_guides()
	var paint := StandardMaterial3D.new()
	paint.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	paint.cull_mode = BaseMaterial3D.CULL_DISABLED
	paint.albedo_color = Color(PAINT.r, PAINT.g, PAINT.b, 0.8)
	paint.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	paint.no_depth_test = false
	var shape := _arrow_mesh(2.3, 1.7)
	var carry := 0.0
	for i in points.size() - 1:
		var a: Vector3 = points[i]
		var b: Vector3 = points[i + 1]
		var dir := (b - a).normalized()
		var length := a.distance_to(b)
		var t := carry
		while t <= length:
			var at := a + dir * t + Vector3(0, 0.07, 0)
			var arrow := _mesh(shape, paint, at, _guides)
			arrow.basis = Basis.looking_at(dir, Vector3.UP)
			arrow.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			t += spacing
		carry = t - length


## Faint glowing breadcrumbs hanging in the air from point a to point b, so the
## next ring can be found after a turn. They pulse in the direction of travel.
func show_crumbs(a: Vector3, b: Vector3) -> void:
	clear_guides()
	var glow := StandardMaterial3D.new()
	glow.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	glow.albedo_color = Color(0.9, 0.95, 1.0, 0.6)
	glow.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	var dir := (b - a).normalized()
	var length := a.distance_to(b)
	var t := 4.0
	while t < length - RING_RADIUS - 1.0:
		var crumb := _mesh(_sphere(0.16), glow.duplicate(), a + dir * t, _guides)
		crumb.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		crumb.set_meta("base_y", crumb.position.y)
		crumb.set_meta("index", _crumbs.size())
		_crumbs.append(crumb)
		t += 3.6


## A big arrow floating above the troll (in addition to the white marker).
func _build_big_arrow() -> void:
	_big_arrow = Node3D.new()
	add_child(_big_arrow)
	var glow := _mat(PAINT, 2.2)
	var head := _mesh(_cone(1.0, 1.6), glow, Vector3(0, 0, 0), _big_arrow)
	head.rotation_degrees.x = 180
	_mesh(_cylinder(0.38, 1.8), glow, Vector3(0, 1.6, 0), _big_arrow)
	_big_arrow.visible = false


## Show or hide the big arrow over the troll.
func show_troll_arrow(on: bool) -> void:
	_big_arrow.visible = on and troll != null


# ------------------------------------------------------- game actions ----

## Put the white marker over a target (null hides it).
func mark(target: Node3D, height := 3.0) -> void:
	_marker_target = target
	_marker_height = height
	_marker.visible = target != null


## A spell leaves the wand. It bends toward the troll if the troll is roughly ahead.
func spawn_bolt(origin: Vector3, direction: Vector3, _caster: Node3D = null) -> void:
	if troll_hp > 0 and troll != null:
		var to_troll := troll.global_position + Vector3.UP * 1.8 - origin
		if direction.angle_to(to_troll) < deg_to_rad(30.0):
			direction = to_troll.normalized()
	var bolt := _mesh(_sphere(0.2), _mat(Color(0.75, 0.95, 1.0), 4.0), origin)
	bolt.set_meta("velocity", direction * 32.0)
	bolt.set_meta("life", 1.4)
	_light(Vector3.ZERO, Color(0.7, 0.9, 1.0), 2.0, 4.0, bolt)
	bolt.add_child(Look.sparkles(Color(0.75, 0.95, 1.0)))
	_bolts.append(bolt)


## The troll falls and the iron gate in the hall's south wall opens.
func kill_troll() -> void:
	if troll == null:
		return
	troll_hp = 0
	_big_arrow.visible = false
	var shrink := create_tween()
	shrink.tween_property(troll, "scale", Vector3(0.05, 0.05, 0.05), 0.6)
	shrink.tween_callback(troll.queue_free)
	open_gate("exit")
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
	if i == rings.size() - 1:
		for wall in _sky_walls:
			wall.queue_free()
		_sky_walls.clear()


func on_platform(point: Vector3) -> bool:
	return absf(point.x - 156.0) < 7.0 and absf(point.z - 22.0) < 6.0 and point.y < 4.0


## The cat has gone through the brown door and is inside the hall.
func in_hall(point: Vector3) -> bool:
	return point.x > 172.5 and absf(point.z - 22.0) < 7.0


## The cat has come out of the tunnel into room 2.
func through_hole(point: Vector3) -> bool:
	return point.x > HOLE_WALL_X + 3.4 and point.x < 203.0


## The hero is next to a lantern (within 1.8 m sideways, close in height).
func at_lantern(point: Vector3, lantern: Node3D) -> bool:
	var d := Vector2(point.x - lantern.global_position.x, point.z - lantern.global_position.z).length()
	return d < 1.8 and absf(point.y - lantern.global_position.y) < 1.5


## The cat is on the ledge, next to the potion.
func at_potion(point: Vector3) -> bool:
	return Vector2(point.x, point.z).distance_to(Vector2(POTION_SPOT.x, POTION_SPOT.z)) < 1.3 and point.y > 4.5


## A bright puff of colour at a spot: used for the curse and the potion.
func puff(at: Vector3, color: Color) -> void:
	var material := _mat(color, 3.0)
	material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	var ball := _mesh(_sphere(0.5), material, at)
	Look.burst(self, at, color)
	var grow := create_tween()
	grow.set_parallel(true)
	grow.tween_property(ball, "scale", Vector3(5, 5, 5), 0.8)
	grow.tween_property(material, "albedo_color:a", 0.0, 0.8)
	grow.chain().tween_callback(ball.queue_free)


func drink_potion() -> void:
	potion.visible = false


## Once the potion is drunk, a stone parapet rises along the ledge edge so the
## hero (a witch again, who cannot climb back) cannot fall off.
func seal_ledge(instant := false) -> void:
	_block(Vector3(224.5, 6.2, 22), Vector3(1, 1.4, 13), STONE, false)
	if instant:
		_ledge_parapet.scale.y = 1.0
		_ledge_parapet.position.y = 6.2
		return
	var rise := create_tween()
	rise.set_parallel(true)
	rise.tween_property(_ledge_parapet, "scale:y", 1.0, 0.8)
	rise.tween_property(_ledge_parapet, "position:y", 6.2, 0.8)


func _physics_process(delta: float) -> void:
	_time += delta
	if troll:
		# Pace north and south across the hall.
		troll.position.z = -14.0 + sin(_time * 0.7) * 6.0
		troll.rotation.y = 0.0
		if _troll_flash > 0.0:
			_troll_flash -= delta
			_troll_body_mat.albedo_color = Color(1, 0.3, 0.3) if _troll_flash > 0.0 else GREEN
		if _big_arrow.visible:
			_big_arrow.global_position = troll.global_position + Vector3(0, 5.4 + sin(_time * 3.0) * 0.3, 0)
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
	potion.position.y = POTION_SPOT.y + sin(_time * 2.5) * 0.08
	for f in _flames:    # torches and candles flicker
		var wobble := 0.75 + 0.25 * sin(_time * 11.0 + f["phase"]) * sin(_time * 7.3 + f["phase"] * 2.0)
		f["light"].light_energy = f["base"] * wobble
		f["mesh"].scale = Vector3(1, 0.85 + 0.3 * wobble, 1)
	for c in _candles:
		c.position.y = c.get_meta("base_y") + sin(_time * 1.3 + c.get_meta("phase")) * 0.12
	for crumb in _crumbs:
		if is_instance_valid(crumb):
			crumb.position.y = crumb.get_meta("base_y") + sin(_time * 2.0 + crumb.get_meta("index")) * 0.1
			var pulse := 0.25 + 0.75 * maxf(0.0, sin(_time * 4.0 - crumb.get_meta("index") * 0.7))
			crumb.material_override.albedo_color.a = 0.15 + 0.6 * pulse
	if _marker_target and is_instance_valid(_marker_target):
		_marker.global_position = _marker_target.global_position + Vector3(0, _marker_height + sin(_time * 3.0) * 0.25, 0)
	elif _marker.visible:
		_marker.visible = false
