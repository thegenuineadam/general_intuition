// Small clumps of grass blades (MultiMesh): muted colour, swaying in the wind,
// shrinking away with distance (the pitch shader carries the far field).
shader_type spatial;
render_mode cull_disabled, diffuse_burley;

uniform vec3 base_color : source_color = vec3(0.22, 0.3, 0.17);
uniform float fade_start = 16.0;
uniform float fade_end = 32.0;

varying float tip;

void vertex() {
	vec3 w = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	float h = clamp(VERTEX.y / 0.35, 0.0, 1.0);
	tip = h;
	float sway = sin(TIME * 1.6 + w.x * 0.7 + w.z * 0.5) * 0.05 + sin(TIME * 3.1 + w.x * 1.9) * 0.015;
	VERTEX.x += sway * h * h;
	VERTEX.z += sway * 0.5 * h * h;
	float d = length((MODELVIEW_MATRIX * vec4(VERTEX, 1.0)).xyz);
	VERTEX.y *= 1.0 - smoothstep(fade_start, fade_end, d);
}

void fragment() {
	vec3 c = base_color * mix(0.55, 1.2, tip);
	c = mix(c, c * vec3(1.2, 1.05, 0.7), 0.3 * tip);
	ALBEDO = c;
	ROUGHNESS = 0.9;
}
