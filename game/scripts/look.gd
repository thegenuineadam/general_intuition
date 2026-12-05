extends RefCounted
## The game's look, shared by the story level and the duel arena: sky, fog,
## sun, the stone / grass / wood surfaces, the vinyl for characters and
## spell sparkles. Techniques after Peccy in Seattle (PdebiePeccyTheGame).

const SKY_SHADER := preload("res://shaders/sky.gdshader")
const STONE_SHADER := preload("res://shaders/stone.gdshader")
const GRASS_SHADER := preload("res://shaders/grass.gdshader")
const GRASS_BLADES_SHADER := preload("res://shaders/grass_blades.gdshader")
const VINYL_SHADER := preload("res://shaders/vinyl.gdshader")
const FLAME_SHADER := preload("res://shaders/flame.gdshader")
const WATER_SHADER := preload("res://shaders/water.gdshader")
const ROOF_SHADER := preload("res://shaders/roof.gdshader")
const WINDOW_SHADER := preload("res://shaders/window.gdshader")
const Flicker = preload("res://scripts/flicker.gd")
const HORIZON := Color(0.93, 0.78, 0.66)

# One material per colour and kind, shared by every block that uses it.
static var _cache := {}


## Sky, fog, glow, ambient occlusion and a low warm sun, as one node.
static func environment() -> Node3D:
	var root := Node3D.new()
	var sky_material := ShaderMaterial.new()
	sky_material.shader = SKY_SHADER
	var sky := Sky.new()
	sky.sky_material = sky_material
	sky.process_mode = Sky.PROCESS_MODE_REALTIME   # the clouds drift
	sky.radiance_size = Sky.RADIANCE_SIZE_64
	var env := Environment.new()
	env.background_mode = Environment.BG_SKY
	env.sky = sky
	env.ambient_light_source = Environment.AMBIENT_SOURCE_SKY
	env.ambient_light_energy = 0.8
	env.tonemap_mode = Environment.TONE_MAPPER_AGX     # soft, filmic highlights
	env.tonemap_exposure = 1.1
	env.tonemap_white = 6.0
	env.glow_enabled = true
	env.glow_intensity = 0.6
	env.glow_bloom = 0.04
	env.glow_hdr_threshold = 1.1
	env.ssao_enabled = true
	env.ssao_radius = 1.4
	env.ssao_intensity = 1.8
	env.ssil_enabled = true          # light bounces a little colour off nearby surfaces
	env.ssil_intensity = 0.7
	env.ssr_enabled = true           # wet floors and water mirror their surroundings
	env.ssr_max_steps = 48
	env.ssr_fade_in = 0.15
	env.ssr_fade_out = 2.0
	env.adjustment_enabled = true
	env.adjustment_saturation = 1.06
	env.adjustment_contrast = 1.06
	# Fog takes the horizon's colour, so distant things melt into the sky.
	env.fog_enabled = true
	env.fog_light_color = HORIZON.darkened(0.15)
	env.fog_density = 0.0011
	env.fog_sky_affect = 0.0
	env.fog_aerial_perspective = 0.15
	# Soft haze with light shafts from the sun and from warm lights.
	env.volumetric_fog_enabled = true
	env.volumetric_fog_density = 0.0015
	env.volumetric_fog_albedo = Color(0.8, 0.74, 0.7)
	env.volumetric_fog_emission = Color(0.0, 0.0, 0.0)
	env.volumetric_fog_anisotropy = 0.6
	env.volumetric_fog_length = 70.0
	env.volumetric_fog_ambient_inject = 0.0
	env.volumetric_fog_sky_affect = 0.0
	var world_env := WorldEnvironment.new()
	world_env.environment = env
	root.add_child(world_env)
	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-24, 32, 0)
	sun.light_color = Color(1.0, 0.8, 0.58)
	sun.light_energy = 1.5
	sun.light_volumetric_fog_energy = 1.4
	sun.shadow_enabled = true
	sun.shadow_blur = 1.5
	sun.directional_shadow_max_distance = 120.0
	root.add_child(sun)
	# A cool fill light from the other side, so shadows are not black.
	var fill := DirectionalLight3D.new()
	fill.rotation_degrees = Vector3(-50, -150, 0)
	fill.light_color = Color(0.78, 0.74, 0.8)
	fill.light_energy = 0.25
	fill.sky_mode = DirectionalLight3D.SKY_MODE_LIGHT_ONLY
	root.add_child(fill)
	return root


## Castle stone blocks on walls, big flagstones on floors.
static func stone(color: Color, block := Vector2(1.2, 0.5), floor_size := Vector2(1.4, 1.1), wet := 0.0) -> ShaderMaterial:
	var key := "stone %s %s %s %s" % [color, block, floor_size, wet]
	if not _cache.has(key):
		var m := ShaderMaterial.new()
		m.shader = STONE_SHADER
		m.set_shader_parameter("base_color", color)
		m.set_shader_parameter("mortar_color", color.darkened(0.5))
		m.set_shader_parameter("block_size", block)
		m.set_shader_parameter("floor_size", floor_size)
		m.set_shader_parameter("wetness", wet)
		_cache[key] = m
	return _cache[key]


## A wooden floor: the stone shader with long thin planks and strong grain.
static func planks(color: Color) -> ShaderMaterial:
	var key := "planks %s" % color
	if not _cache.has(key):
		var m := ShaderMaterial.new()
		m.shader = STONE_SHADER
		m.set_shader_parameter("base_color", color)
		m.set_shader_parameter("mortar_color", color.darkened(0.6))
		m.set_shader_parameter("block_size", Vector2(2.4, 0.3))
		m.set_shader_parameter("floor_size", Vector2(0.3, 2.4))
		m.set_shader_parameter("grain_amount", 0.6)
		m.set_shader_parameter("groove_width", 0.012)
		m.set_shader_parameter("grime", 0.1)
		m.set_shader_parameter("wood", 1.0)
		m.set_shader_parameter("soot", 0.1)
		_cache[key] = m
	return _cache[key]


static func grass(color: Color) -> ShaderMaterial:
	var key := "grass %s" % color
	if not _cache.has(key):
		var m := ShaderMaterial.new()
		m.shader = GRASS_SHADER
		m.set_shader_parameter("base_color", color)
		_cache[key] = m
	return _cache[key]


## Real 3D grass blades scattered over a rectangle (x, z), swaying in the wind.
## Muted colour, no collision. Blades shrink away beyond ~30 m, so only the
## ground near the camera pays for them. Add the result as a child of the pitch.
static func grass_field(area_min: Vector2, area_max: Vector2, y := 0.0, density := 0.6, color := Color(0.22, 0.3, 0.17)) -> Node3D:
	# One clump = 3 crossed thin blades (each a tilted triangle strip).
	var verts := PackedVector3Array()
	var rng := RandomNumberGenerator.new()
	rng.seed = 7
	for b in 5:
		var ang := rng.randf() * TAU
		var dir := Vector3(cos(ang), 0, sin(ang))
		var side := Vector3(-dir.z, 0, dir.x)
		var base := dir * rng.randf_range(0.0, 0.12)
		var hgt := rng.randf_range(0.2, 0.35)
		var lean := dir * rng.randf_range(0.03, 0.1)
		verts.append_array([base - side * 0.012, base + side * 0.012, base + lean + Vector3(0, hgt, 0)])
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	var mat := ShaderMaterial.new()
	mat.shader = GRASS_BLADES_SHADER
	mat.set_shader_parameter("base_color", color)
	mesh.surface_set_material(0, mat)

	var size := area_max - area_min
	var count := int(size.x * size.y * density)
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.mesh = mesh
	mm.instance_count = count
	for i in count:
		var t := Transform3D(Basis(Vector3.UP, rng.randf() * TAU).scaled(Vector3.ONE * rng.randf_range(0.8, 1.4)),
			Vector3(rng.randf_range(area_min.x, area_max.x), y, rng.randf_range(area_min.y, area_max.y)))
		mm.set_instance_transform(i, t)
	var inst := MultiMeshInstance3D.new()
	inst.name = "GrassField"
	inst.multimesh = mm
	inst.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	return inst


## Soft-touch vinyl, like a toy figure (see shaders/vinyl.gdshader).
static func vinyl(color: Color, glow := 0.0) -> ShaderMaterial:
	var key := "vinyl %s %s" % [color, glow]
	if not _cache.has(key):
		var m := ShaderMaterial.new()
		m.shader = VINYL_SHADER
		m.set_shader_parameter("albedo", color)
		m.set_shader_parameter("glow", glow)
		_cache[key] = m
	return _cache[key]


## A trail of tiny glowing sparks, for spells. Add it as a child of the bolt.
static func sparkles(color: Color, amount := 40, life := 0.45) -> CPUParticles3D:
	var sparks := CPUParticles3D.new()
	sparks.amount = amount
	sparks.lifetime = life
	sparks.local_coords = false       # sparks stay where they were made: a trail
	sparks.direction = Vector3.UP
	sparks.spread = 180.0
	sparks.initial_velocity_min = 0.3
	sparks.initial_velocity_max = 1.5
	sparks.gravity = Vector3(0, -1.5, 0)
	sparks.scale_amount_min = 0.5
	sparks.scale_amount_max = 1.2
	var curve := Curve.new()
	curve.add_point(Vector2(0, 1))
	curve.add_point(Vector2(1, 0))
	sparks.scale_amount_curve = curve
	var dot := SphereMesh.new()
	dot.radius = 0.05
	dot.height = 0.1
	dot.radial_segments = 6
	dot.rings = 3
	var m := StandardMaterial3D.new()
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.albedo_color = color
	m.emission_enabled = true
	m.emission = color
	m.emission_energy_multiplier = 4.0
	dot.material = m
	sparks.mesh = dot
	return sparks


## A one-off burst of sparks at a spot (hits, curses, potions). Frees itself.
static func burst(parent: Node3D, at: Vector3, color: Color) -> void:
	var sparks := sparkles(color, 60, 0.8)
	sparks.one_shot = true
	sparks.explosiveness = 0.95
	sparks.initial_velocity_min = 2.0
	sparks.initial_velocity_max = 5.0
	sparks.gravity = Vector3(0, -6, 0)
	parent.add_child(sparks)
	sparks.global_position = at
	sparks.emitting = true
	sparks.finished.connect(sparks.queue_free)


## Dark slate roof tiles for towers (cones or boxes). See shaders/roof.gdshader.
static func roof(color := Color(0.24, 0.25, 0.29), tiles := Vector2(20, 9)) -> ShaderMaterial:
	var key := "roof %s %s" % [color, tiles]
	if not _cache.has(key):
		var m := ShaderMaterial.new()
		m.shader = ROOF_SHADER
		m.set_shader_parameter("base_color", color)
		m.set_shader_parameter("tiles", tiles)
		_cache[key] = m
	return _cache[key]


## A small dim warm window; put it on a QuadMesh or a thin box face.
static func window_glow(energy := 0.9) -> ShaderMaterial:
	var key := "window %s" % energy
	if not _cache.has(key):
		var m := ShaderMaterial.new()
		m.shader = WINDOW_SHADER
		m.set_shader_parameter("energy", energy)
		_cache[key] = m
	return _cache[key]


## Water with gentle ripples and a warm sky shine, for lakes and fountains.
static func water(clarity := 0.82, wave_height := 0.05) -> ShaderMaterial:
	var key := "water %s %s" % [clarity, wave_height]
	if not _cache.has(key):
		var m := ShaderMaterial.new()
		m.shader = WATER_SHADER
		m.set_shader_parameter("clarity", clarity)
		m.set_shader_parameter("wave_height", wave_height)
		_cache[key] = m
	return _cache[key]


## A flickering flame card (camera-facing). size = height in metres.
static func flame(size := 0.5, seed := 0.0) -> MeshInstance3D:
	var quad := QuadMesh.new()
	quad.size = Vector2(size * 0.55, size)
	var m := ShaderMaterial.new()
	m.shader = FLAME_SHADER
	m.set_shader_parameter("seed", seed)
	var card := MeshInstance3D.new()
	card.mesh = quad
	card.material_override = m
	card.position.y = size * 0.5
	card.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	return card


## A flickering warm light (no shadows, so it is cheap). Used by torch and candle.
static func _warm_light(energy: float, range_m: float) -> OmniLight3D:
	var lamp := OmniLight3D.new()
	lamp.light_color = Color(1.0, 0.62, 0.3)
	lamp.light_energy = energy
	lamp.omni_range = range_m
	lamp.omni_attenuation = 1.6
	lamp.light_volumetric_fog_energy = 1.5
	lamp.set_script(Flicker)
	return lamp


## A wall torch: iron bracket, a flame and a flickering light. Its origin is
## the bracket's fixing point, the torch leans out along local +Z, so turn the
## node (rotation.y) until +Z points away from the wall. Place with add_child.
static func torch(light_energy := 1.8, light_range := 8.0) -> Node3D:
	var root := Node3D.new()
	var iron := StandardMaterial3D.new()
	iron.albedo_color = Color(0.12, 0.11, 0.1)
	iron.roughness = 0.6
	iron.metallic = 0.7
	var arm := MeshInstance3D.new()
	var arm_mesh := BoxMesh.new()
	arm_mesh.size = Vector3(0.08, 0.08, 0.45)
	arm.mesh = arm_mesh
	arm.material_override = iron
	arm.position = Vector3(0, 0, 0.22)
	root.add_child(arm)
	var cup := MeshInstance3D.new()
	var cup_mesh := CylinderMesh.new()
	cup_mesh.top_radius = 0.13
	cup_mesh.bottom_radius = 0.07
	cup_mesh.height = 0.3
	cup.mesh = cup_mesh
	cup.material_override = iron
	cup.position = Vector3(0, 0.12, 0.45)
	root.add_child(cup)
	var fire := flame(0.6, randf())
	fire.position = Vector3(0, 0.27, 0.45)
	root.add_child(fire)
	var lamp := _warm_light(light_energy, light_range)
	lamp.position = Vector3(0, 0.6, 0.5)
	root.add_child(lamp)
	return root


## A candle standing on the ground (or a table) at its origin, with a small
## flame and a dim flickering light.
static func candle(light_energy := 0.7, light_range := 4.0) -> Node3D:
	var root := Node3D.new()
	var wax := MeshInstance3D.new()
	var wax_mesh := CylinderMesh.new()
	wax_mesh.top_radius = 0.035
	wax_mesh.bottom_radius = 0.04
	wax_mesh.height = 0.22
	wax.mesh = wax_mesh
	var wax_mat := StandardMaterial3D.new()
	wax_mat.albedo_color = Color(0.85, 0.8, 0.7)
	wax_mat.roughness = 0.5
	wax.material_override = wax_mat
	wax.position.y = 0.11
	root.add_child(wax)
	var fire := flame(0.16, randf())
	fire.position.y = 0.22
	root.add_child(fire)
	var lamp := _warm_light(light_energy, light_range)
	lamp.position.y = 0.35
	root.add_child(lamp)
	return root
