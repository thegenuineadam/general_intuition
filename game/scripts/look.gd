extends RefCounted
## The game's look, shared by the story level and the duel arena:
## sky, fog, sun and the "soft vinyl toy" material for characters.

const SKY_SHADER := preload("res://shaders/sky.gdshader")
const HORIZON := Color(0.93, 0.78, 0.66)


## Sky, fog, glow, ambient occlusion and a low warm sun, as one node.
static func environment() -> Node3D:
	var root := Node3D.new()
	var sky_material := ShaderMaterial.new()
	sky_material.shader = SKY_SHADER
	var sky := Sky.new()
	sky.sky_material = sky_material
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
	root.add_child(fill)
	return root


## Soft-touch vinyl, like a toy figure: a satin clear coat and a soft rim of
## light around the edges, so characters read clearly against the world.
static func vinyl(color: Color, glow := 0.0) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_color = color
	m.roughness = 0.55
	m.rim_enabled = true
	m.rim = 0.45
	m.rim_tint = 0.6
	m.clearcoat_enabled = true
	m.clearcoat = 0.35
	m.clearcoat_roughness = 0.4
	if glow > 0.0:
		m.emission_enabled = true
		m.emission = color
		m.emission_energy_multiplier = glow
	return m
