extends RefCounted
## Far-away scenery around a play area: rolling hills and mountains, a lake,
## a dark pine forest and a big castle on a cliff. Nothing here has collision
## and nothing enters the play area. Build it once:
##     add_child(Backdrop.build(Vector2(-50, -150), Vector2(50, 150)))

const Look = preload("res://scripts/look.gd")

const MARGIN := 900.0       # how far the scenery reaches past the play area
const GRID := 84            # keep startup mesh generation light on the main thread
const CLEAR := 60.0         # flat ground right around the play area
const LAKE_RADIUS := 130.0
const FOREST_COUNT := 2200


## Everything as one Node3D. area_min / area_max are the play area's x and z
## limits. ground_y is the height of the play floor. The lake sits on the +x
## side and the castle on the -x side (set castle_side to -1 to swap them).
static func build(area_min: Vector2, area_max: Vector2, ground_y := 0.0, castle_side := -1.0) -> Node3D:
	var root := Node3D.new()
	root.name = "Backdrop"
	var info := _Info.new()
	info.area_min = area_min
	info.area_max = area_max
	info.ground_y = ground_y
	var middle := (area_min + area_max) * 0.5
	info.lake = Vector2(area_max.x + 280.0, middle.y) if castle_side < 0.0 else Vector2(area_min.x - 280.0, middle.y)
	info.castle = Vector2(area_min.x - 440.0, middle.y) if castle_side < 0.0 else Vector2(area_max.x + 440.0, middle.y)
	info.noise = FastNoiseLite.new()
	info.noise.seed = 7
	info.noise.frequency = 0.0022
	info.noise.fractal_octaves = 4
	root.add_child(_terrain(info))
	root.add_child(_lake(info))
	root.add_child(_forest(info))
	root.add_child(_castle(info))
	return root


## Small bundle of the numbers every part needs.
class _Info:
	var area_min: Vector2
	var area_max: Vector2
	var ground_y: float
	var lake: Vector2
	var castle: Vector2
	var noise: FastNoiseLite

	## Distance from a point to the play area's rectangle (0 inside).
	func dist_to_area(x: float, z: float) -> float:
		var dx := maxf(maxf(area_min.x - x, x - area_max.x), 0.0)
		var dz := maxf(maxf(area_min.y - z, z - area_max.y), 0.0)
		return sqrt(dx * dx + dz * dz)

	## Ground height of the scenery at a spot.
	func height(x: float, z: float) -> float:
		var d := dist_to_area(x, z)
		var n := noise.get_noise_2d(x, z) * 0.5 + 0.5
		var rise := smoothstep(CLEAR, 520.0, d) * (0.15 + 0.85 * smoothstep(LAKE_RADIUS * 1.3, LAKE_RADIUS * 3.0, Vector2(x, z).distance_to(lake)))
		var h := ground_y - 1.0 + rise * (25.0 + 190.0 * pow(n, 1.6)) + n * 5.0 * smoothstep(CLEAR, 160.0, d)
		var lake_mask := 1.0 - smoothstep(LAKE_RADIUS * 0.55, LAKE_RADIUS, Vector2(x, z).distance_to(lake))
		h = lerpf(h, ground_y - 7.0, lake_mask)
		var hill := 1.0 - smoothstep(60.0, 190.0, Vector2(x, z).distance_to(castle))
		h = lerpf(h, ground_y + 70.0, hill)
		return h


## The hills: one big mesh with vertex colours (muted green low, grey rock high).
static func _terrain(info: _Info) -> MeshInstance3D:
	var lo := info.area_min - Vector2.ONE * MARGIN
	var hi := info.area_max + Vector2.ONE * MARGIN
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var grass_col := Color(0.12, 0.17, 0.13)
	var rock_col := Color(0.27, 0.26, 0.26)
	for j in GRID + 1:
		for i in GRID + 1:
			var x := lerpf(lo.x, hi.x, float(i) / GRID)
			var z := lerpf(lo.y, hi.y, float(j) / GRID)
			var h := info.height(x, z)
			var up := clampf((h - info.ground_y) / 160.0, 0.0, 1.0)
			var col := grass_col.lerp(rock_col, smoothstep(0.15, 0.7, up))
			col = col * (0.9 + 0.2 * (info.noise.get_noise_2d(x * 6.0, z * 6.0) * 0.5 + 0.5))
			st.set_color(col)
			st.add_vertex(Vector3(x, h, z))
	for j in GRID:
		for i in GRID:
			var a := j * (GRID + 1) + i
			var b := a + 1
			var c := a + GRID + 1
			var d := c + 1
			st.add_index(a)
			st.add_index(b)
			st.add_index(c)
			st.add_index(b)
			st.add_index(d)
			st.add_index(c)
	st.generate_normals()
	var mat := StandardMaterial3D.new()
	mat.vertex_color_use_as_albedo = true
	mat.roughness = 1.0
	var mesh_instance := MeshInstance3D.new()
	mesh_instance.mesh = st.commit()
	mesh_instance.material_override = mat
	mesh_instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	return mesh_instance


## The lake: a flat disc of water sitting in the carved bowl.
static func _lake(info: _Info) -> MeshInstance3D:
	var disc := CylinderMesh.new()
	disc.top_radius = LAKE_RADIUS + 20.0
	disc.bottom_radius = LAKE_RADIUS + 20.0
	disc.height = 0.2
	disc.radial_segments = 48
	disc.rings = 1
	var water := MeshInstance3D.new()
	water.mesh = disc
	water.material_override = Look.water(0.85, 0.12)
	water.position = Vector3(info.lake.x, info.ground_y - 4.2, info.lake.y)
	water.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	return water


## Thousands of dark pines, as one MultiMesh (one draw call).
static func _forest(info: _Info) -> MultiMeshInstance3D:
	# One pine: three stacked cones.
	var st := SurfaceTool.new()
	var pine := ArrayMesh.new()
	var layers := [[0.0, 3.0, 8.0], [3.0, 2.3, 7.0], [6.0, 1.5, 6.0]]
	for layer in layers:
		var cone := CylinderMesh.new()
		cone.top_radius = 0.0
		cone.bottom_radius = layer[1]
		cone.height = layer[2]
		cone.radial_segments = 6
		cone.rings = 1
		st.append_from(cone, 0, Transform3D(Basis(), Vector3(0, layer[0] + layer[2] * 0.5 + 1.0, 0)))
	st.generate_normals()
	pine = st.commit()
	var mat := StandardMaterial3D.new()
	mat.albedo_color = Color(0.08, 0.11, 0.1)       # dark grey-green: never competes with a green target
	mat.roughness = 1.0
	pine.surface_set_material(0, mat)
	var rng := RandomNumberGenerator.new()
	rng.seed = 11
	var lo := info.area_min - Vector2.ONE * 650.0
	var hi := info.area_max + Vector2.ONE * 650.0
	var spots: Array[Transform3D] = []
	var tries := 0
	while spots.size() < FOREST_COUNT and tries < FOREST_COUNT * 6:
		tries += 1
		var x := rng.randf_range(lo.x, hi.x)
		var z := rng.randf_range(lo.y, hi.y)
		if info.dist_to_area(x, z) < 150.0:
			continue
		if info.noise.get_noise_2d(x * 3.1 + 100.0, z * 3.1) < -0.05:
			continue           # clearings
		var h := info.height(x, z)
		if h < info.ground_y - 1.5 or h > info.ground_y + 80.0:
			continue
		if Vector2(x, z).distance_to(info.lake) < LAKE_RADIUS + 5.0:
			continue
		if Vector2(x, z).distance_to(info.castle) < 120.0:
			continue
		var s := rng.randf_range(0.9, 1.7)
		spots.append(Transform3D(Basis().scaled(Vector3(s, s * rng.randf_range(0.9, 1.4), s)), Vector3(x, h - 0.5, z)))
	var multi := MultiMesh.new()
	multi.transform_format = MultiMesh.TRANSFORM_3D
	multi.mesh = pine
	multi.instance_count = spots.size()
	for i in spots.size():
		multi.set_instance_transform(i, spots[i])
	var forest := MultiMeshInstance3D.new()
	forest.multimesh = multi
	forest.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	return forest


## The castle: a keep, a ring of towers with slate roofs, walls, on a rocky cliff.
static func _castle(info: _Info) -> Node3D:
	var castle := Node3D.new()
	castle.position = Vector3(info.castle.x, info.ground_y + 70.0, info.castle.y)
	castle.scale = Vector3.ONE * 1.5
	var wall_stone := Look.stone(Color(0.5, 0.47, 0.43), Vector2(4.0, 2.0), Vector2(4.0, 4.0))
	var cliff_stone := Look.stone(Color(0.33, 0.31, 0.3), Vector2(7.0, 4.0), Vector2(6.0, 6.0))
	var rng := RandomNumberGenerator.new()
	rng.seed = 5
	# The cliff.
	var cliff := CylinderMesh.new()
	cliff.top_radius = 62.0
	cliff.bottom_radius = 100.0
	cliff.height = 90.0
	cliff.radial_segments = 16
	_add(castle, cliff, cliff_stone, Vector3(0, -45, 0))
	# The central keep and a long hall.
	_add(castle, _box(46, 40, 34), wall_stone, Vector3(0, 20, 0))
	_add(castle, _box(90, 22, 20), wall_stone, Vector3(0, 11, -4))
	# Towers, each with a conical slate roof and a few small lit windows.
	var towers := [
		[Vector3(-40, 0, -14), 6.5, 62.0], [Vector3(42, 0, -12), 7.0, 55.0],
		[Vector3(-16, 0, 24), 5.5, 78.0], [Vector3(20, 0, 22), 8.0, 70.0],
		[Vector3(0, 0, -30), 9.0, 92.0], [Vector3(-52, 0, 14), 5.0, 44.0],
		[Vector3(54, 0, 12), 5.0, 48.0]]
	for t in towers:
		var radius: float = t[1]
		var tall: float = t[2]
		var body := CylinderMesh.new()
		body.top_radius = radius
		body.bottom_radius = radius * 1.05
		body.height = tall
		body.radial_segments = 12
		_add(castle, body, wall_stone, t[0] + Vector3(0, tall * 0.5, 0))
		var roof := CylinderMesh.new()
		roof.top_radius = 0.0
		roof.bottom_radius = radius * 1.3
		roof.height = radius * 3.4
		roof.radial_segments = 12
		_add(castle, roof, Look.roof(Color(0.22, 0.23, 0.27), Vector2(18, 10)), t[0] + Vector3(0, tall + roof.height * 0.5, 0))
		var count := 3 + int(tall / 25.0)
		for k in count:
			var angle := rng.randf() * TAU
			var rise := rng.randf_range(0.35, 0.9) * tall
			_window(castle, t[0] + Vector3(cos(angle) * (radius + 0.1), rise, sin(angle) * (radius + 0.1)), Vector2(cos(angle), sin(angle)))
	# Windows along the keep and the hall.
	for k in 16:
		var side := -1.0 if rng.randf() < 0.5 else 1.0
		var at := Vector3(rng.randf_range(-20.0, 20.0), rng.randf_range(10.0, 34.0), side * 17.1)
		_window(castle, at, Vector2(0, side))
	return castle


## A small warm window on a wall. Face is a flat direction (x, z) pointing away from the wall.
static func _window(parent: Node3D, at: Vector3, face: Vector2) -> void:
	var quad := QuadMesh.new()
	quad.size = Vector2(2.6, 4.2)
	var window := MeshInstance3D.new()
	window.mesh = quad
	window.material_override = Look.window_glow(1.0)
	window.position = at
	window.rotation.y = atan2(face.x, face.y)
	window.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	parent.add_child(window)


static func _box(x: float, y: float, z: float) -> BoxMesh:
	var box := BoxMesh.new()
	box.size = Vector3(x, y, z)
	return box


static func _add(parent: Node3D, mesh: Mesh, material: Material, pos: Vector3) -> void:
	var instance := MeshInstance3D.new()
	instance.mesh = mesh
	instance.material_override = material
	instance.position = pos
	instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	parent.add_child(instance)
