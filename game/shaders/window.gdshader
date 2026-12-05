// A small, dim, warm lit window with a cross of dark bars. Each window
// glows a little differently, picked from its position in the world.
shader_type spatial;
render_mode blend_mix, cull_back, unshaded;

#include "res://shaders/noise.gdshaderinc"

uniform vec3 glow_color : source_color = vec3(1.0, 0.62, 0.28);
uniform float energy = 0.9;            // keep it DIM: it must not look like a target

varying vec3 centre;

void vertex() {
	centre = (MODEL_MATRIX * vec4(0.0, 0.0, 0.0, 1.0)).xyz;
}

void fragment() {
	vec2 u = UV - 0.5;
	float pane = 1.0 - smoothstep(0.4, 0.46, max(abs(u.x), abs(u.y) * 0.8));
	float bars = 1.0 - (smoothstep(0.02, 0.05, abs(u.x)) * smoothstep(0.02, 0.05, abs(u.y)));
	float variance = 0.6 + 0.5 * hash12(centre.xz + centre.y);
	float flicker = 0.92 + 0.08 * sin(TIME * 2.0 + centre.x * 3.0);
	vec3 col = glow_color * energy * variance * flicker * (1.0 - 0.8 * bars);
	ALBEDO = mix(vec3(0.03), col, pane);
}
