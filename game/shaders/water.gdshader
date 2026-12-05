// Water for the lake and the fountain: dark warm-grey body, small moving
// ripples and a warm sky-coloured shine that grows at grazing angles
// (fresnel). The engine's own sky reflections add the rest.
shader_type spatial;
render_mode blend_mix, cull_back;

#include "res://shaders/noise.gdshaderinc"

uniform vec3 deep_color : source_color = vec3(0.07, 0.09, 0.10);
uniform vec3 shine_color : source_color = vec3(0.95, 0.72, 0.52);
uniform float wave_scale = 0.35;
uniform float wave_height = 0.05;
uniform float ripple_speed = 0.6;
uniform float clarity = 0.82;       // 1 = opaque

varying vec3 world_pos;

void vertex() {
	world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

void fragment() {
	vec2 p = world_pos.xz * wave_scale;
	float t = TIME * ripple_speed;
	float h = fbm(p + vec2(t, t * 0.6)) + 0.5 * fbm(p * 2.3 - vec2(t * 0.8, t));
	NORMAL = bump_normal(VERTEX, NORMAL, h * wave_height);
	float fres = pow(1.0 - clamp(dot(NORMAL, VIEW), 0.0, 1.0), 3.0);
	ALBEDO = deep_color;
	ROUGHNESS = 0.04;
	SPECULAR = 0.9;
	EMISSION = shine_color * (0.04 + fres * 0.5);
	ALPHA = mix(clarity, 1.0, fres);
}
