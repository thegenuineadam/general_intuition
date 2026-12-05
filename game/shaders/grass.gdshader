// A mown pitch: multi-scale colour breakup (yellow-green, olive, dry patches,
// damp hollows), fine blade streaks along the mowing direction, mowing stripes
// that change shade with view direction, and detail that fades with distance.
// Kept muted, so a bright GREEN target still stands out.
shader_type spatial;
render_mode blend_mix, cull_back, diffuse_burley;

#include "res://shaders/noise.gdshaderinc"

uniform vec3 base_color : source_color = vec3(0.24, 0.32, 0.22);
uniform float stripe_width = 6.0;    // metres
uniform float stripe_amount = 0.09;

varying vec3 world_pos;

void vertex() {
	world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

void fragment() {
	vec2 p = world_pos.xz;
	float dist = length(VERTEX);
	float near = 1.0 - smoothstep(6.0, 40.0, dist);
	float patches = fbm(p * 0.06);
	float mid = fbm(p * 0.4 + 3.0);
	float tufts = fbm(p * 1.1);
	// Blades: thin streaks stretched along z (the mowing direction).
	float streaks = vnoise(vec2(p.x * 38.0, p.y * 3.0));
	float fine = vnoise(vec2(p.x * 90.0, p.y * 7.0));

	vec3 col = base_color;
	col *= 0.78 + 0.44 * patches;
	col = mix(col, col * vec3(1.22, 1.08, 0.7), smoothstep(0.5, 0.75, mid) * 0.55);     // yellow-green
	col = mix(col, col * vec3(1.0, 0.93, 0.62), smoothstep(0.62, 0.8, fbm(p * 0.17 + 9.0)) * 0.6);  // olive, dry
	col = mix(col, vec3(0.34, 0.3, 0.2), smoothstep(0.7, 0.85, fbm(p * 0.9 + 40.0)) * 0.35 * near);  // straw flecks
	col *= 1.0 - 0.28 * smoothstep(0.55, 0.78, fbm(p * 0.11 + 21.0));                  // damp hollows
	col = mix(col, col * vec3(0.9, 1.08, 1.0), smoothstep(0.6, 0.75, fbm(p * 0.35 + 5.0)) * 0.4);
	col = mix(col, vec3(0.24, 0.2, 0.15), smoothstep(0.7, 0.82, fbm(p * 0.18 + 31.0)) * 0.3);

	// Mowing stripes look lighter looking along the lie of the blades, darker across.
	float stripe = step(0.5, fract(p.y / (stripe_width * 2.0))) * 2.0 - 1.0;
	vec3 wview = normalize((INV_VIEW_MATRIX * vec4(VIEW, 0.0)).xyz);
	float along = abs(wview.z);
	col *= 1.0 + stripe * stripe_amount * (0.5 + (along - 0.5) * 1.6);

	col *= mix(1.0, 0.8 + 0.4 * streaks, near);
	col *= mix(1.0, 0.92 + 0.16 * fine, near);
	col *= 0.92 + 0.16 * tufts;
	ALBEDO = col;
	ROUGHNESS = 0.92;
	SPECULAR = 0.25;
	NORMAL = bump_normal(VERTEX, NORMAL, ((tufts * 0.5 + streaks * 0.5) * near + mid * 0.3) * 0.025);
}
