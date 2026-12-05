// A flickering flame on a camera-facing card. Glows additively, so it needs
// no lighting. A teardrop shape that licks sideways with noise over time.
shader_type spatial;
render_mode unshaded, blend_add, depth_draw_never, cull_disabled;

#include "res://shaders/noise.gdshaderinc"

uniform vec3 core_color : source_color = vec3(1.0, 0.92, 0.65);
uniform vec3 edge_color : source_color = vec3(1.0, 0.42, 0.1);
uniform float intensity = 1.6;
uniform float seed = 0.0;
uniform float speed = 3.5;

void vertex() {
	// Always face the camera, keep the card's own size.
	vec3 s = vec3(length(MODEL_MATRIX[0].xyz), length(MODEL_MATRIX[1].xyz), length(MODEL_MATRIX[2].xyz));
	mat4 face = mat4(INV_VIEW_MATRIX[0] * s.x, INV_VIEW_MATRIX[1] * s.y, INV_VIEW_MATRIX[2] * s.z, MODEL_MATRIX[3]);
	MODELVIEW_MATRIX = VIEW_MATRIX * face;
}

void fragment() {
	float h = 1.0 - UV.y;                       // 0 at the base, 1 at the tip
	float x = (UV.x - 0.5) * 2.0;
	float t = TIME * speed + seed * 10.0;
	float lick = (fbm(vec2(h * 2.5 - t * 0.9, seed + t * 0.3)) - 0.5) * 0.9 * h;
	float width = mix(0.62, 0.0, pow(h, 0.75)) * (0.85 + 0.15 * sin(t * 2.3 + seed));
	float d = abs(x - lick) / max(width, 0.001);
	float body = (1.0 - smoothstep(0.35, 1.0, d)) * smoothstep(0.0, 0.08, h);
	float core = (1.0 - smoothstep(0.0, 0.8, d)) * (1.0 - smoothstep(0.0, 0.7, h));
	vec3 col = mix(edge_color, core_color, core);
	ALBEDO = col * body * intensity;
	ALPHA = body;
}
