// A soft dark blob on the ground under a character, so it looks planted.
// Darkest in the middle, fading to nothing at the edge. Fades as the
// character rises (lift is set from the game: 0 on the ground, 1 high up).
shader_type spatial;
render_mode unshaded, blend_mix, depth_draw_never, cull_disabled;

uniform float strength = 0.55;
uniform float lift = 0.0;

void fragment() {
	float r = length(UV - vec2(0.5)) * 2.0;
	float blob = (1.0 - smoothstep(0.2, 1.0, r));
	ALBEDO = vec3(0.0);
	ALPHA = blob * blob * strength * (1.0 - clamp(lift, 0.0, 1.0));
}
