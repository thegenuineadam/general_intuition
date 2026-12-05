extends RefCounted
## The game's look, shared by the story level and the duel arena: sky, fog,
## sun, the stone / grass / wood surfaces, the vinyl for characters and
## spell sparkles. Techniques after Peccy in Seattle (PdebiePeccyTheGame).

const SKY_SHADER := preload("res://shaders/sky.gdshader")
const STONE_SHADER := preload("res://shaders/stone.gdshader")
const GRASS_SHADER := preload("res://shaders/grass.gdshader")
const VINYL_SHADER := preload("res://shaders/vinyl.gdshader")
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
	env.ambient_light_energy = 0.75
	env.tonemap_mode = Environment.TONE_MAPPER_FILMIC
	env.tonemap_exposure = 1.05
	env.glow_enabled = true
	env.glow_intensity = 0.7
	env.glow_bloom = 0.05
	env.ssao_enabled = true
	env.ssao_radius = 1.2
	env.ssao_intensity = 1.6
	env.ssil_enabled = true          # light bounces a little colour off nearby surfaces
	env.ssil_intensity = 0.6
	env.adjustment_enabled = true
	env.adjustment_saturation = 1.08
	env.adjustment_contrast = 1.04
	# Fog takes the horizon's colour, so distant things melt into the sky.
	env.fog_enabled = true
	env.fog_light_color = HORIZON.darkened(0.15)
	env.fog_density = 0.0045
	env.fog_sky_affect = 0.0
	env.fog_aerial_perspective = 0.4
	var world_env := WorldEnvironment.new()
	world_env.environment = env
	root.add_child(world_env)
	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-24, 32, 0)
	sun.light_color = Color(1.0, 0.86, 0.72)
	sun.light_energy = 1.35
	sun.shadow_enabled = true
	sun.shadow_blur = 1.5
	sun.directional_shadow_max_distance = 120.0
	root.add_child(sun)
	# A cool fill light from the other side, so shadows are not black.
	var fill := DirectionalLight3D.new()
	fill.rotation_degrees = Vector3(-50, -150, 0)
	fill.light_color = Color(0.7, 0.75, 0.9)
	fill.light_energy = 0.25
	fill.sky_mode = DirectionalLight3D.SKY_MODE_LIGHT_ONLY
	root.add_child(fill)
	return root


## Castle stone blocks on walls, big flagstones on floors.
static func stone(color: Color, block := Vector2(1.2, 0.5), floor_size := Vector2(1.4, 1.1)) -> ShaderMaterial:
	var key := "stone %s %s %s" % [color, block, floor_size]
	if not _cache.has(key):
		var m := ShaderMaterial.new()
		m.shader = STONE_SHADER
		m.set_shader_parameter("base_color", color)
		m.set_shader_parameter("mortar_color", color.darkened(0.5))
		m.set_shader_parameter("block_size", block)
		m.set_shader_parameter("floor_size", floor_size)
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
