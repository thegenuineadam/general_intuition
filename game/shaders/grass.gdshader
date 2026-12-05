// A mown pitch: mottled grass with light and dark mowing stripes, fine
// blade specks and a soft bumpy surface. Kept muted, so a bright GREEN
// target still stands out against it.
shader_type spatial;
render_mode blend_mix, cull_back, diffuse_burley;

#include "res://shaders/noise.gdshaderinc"

uniform vec3 base_color : source_color = vec3(0.24, 0.32, 0.22);
uniform float stripe_width = 6.0;    // metres
uniform float stripe_amount = 0.07;

varying vec3 world_pos;

void vertex() {
	world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

void fragment() {
	vec2 p = world_pos.xz;
	float patches = fbm(p * 0.08);
	float tufts = fbm(p * 0.9);
	float blades = vnoise(p * 30.0);
	float stripe = step(0.5, fract(p.y / (stripe_width * 2.0)));

	vec3 col = base_color;
	col *= 0.82 + 0.36 * patches;
	col = mix(col, col * vec3(1.15, 1.08, 0.85), smoothstep(0.55, 0.8, tufts) * 0.5);  // dry yellowish tufts
	// Clover patches (cooler, softer) and bare dirt (brown), both muted.
	float clover = smoothstep(0.6, 0.75, fbm(p * 0.35 + 5.0));
	col = mix(col, col * vec3(0.9, 1.08, 1.0), clover * 0.6);
	float dirt = smoothstep(0.66, 0.8, fbm(p * 0.18 + 21.0));
	col = mix(col, vec3(0.24, 0.2, 0.15), dirt * 0.4);
	col *= 1.0 + (stripe - 0.5) * 2.0 * stripe_amount;
	col *= 0.92 + 0.16 * blades;
	ALBEDO = col;
	ROUGHNESS = 0.95;
	NORMAL = bump_normal(VERTEX, NORMAL, (tufts * 0.6 + blades * 0.4) * 0.02);
}
