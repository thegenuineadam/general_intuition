// Soft-touch vinyl for characters, after Peccy in Seattle's Peccy material:
//   - a slight shade variation and a fine "orange peel" bump on the surface
//   - wrap lighting, so light creeps a little past the edge of the lit side
//     (the soft, toy-like look) and a warm glow where light comes from behind
//   - a satin highlight and a soft sheen around the outline
shader_type spatial;
render_mode blend_mix, cull_back;

#include "res://shaders/noise.gdshaderinc"

uniform vec3 albedo : source_color = vec3(0.8, 0.3, 0.1);
uniform float glow = 0.0;          // self-light, for magic things
uniform float wrap = 0.4;          // 0 = plain lighting, 1 = very soft
uniform float sheen = 0.35;        // soft light around the outline
uniform float gloss = 0.4;         // strength of the satin highlight
uniform float peel = 1.0;          // strength of the fine surface bump

varying vec3 local_pos;

void vertex() {
	local_pos = VERTEX;
}

void fragment() {
	float shade = vnoise(local_pos.xy * 5.0 + local_pos.z * 3.0);
	ALBEDO = albedo * (0.95 + 0.1 * shade);
	ROUGHNESS = 0.5;
	float bumps = vnoise(local_pos.xy * 160.0 + local_pos.z * 90.0);
	NORMAL = bump_normal(VERTEX, NORMAL, bumps * 0.0004 * peel);
	float edge = pow(1.0 - clamp(dot(NORMAL, VIEW), 0.0, 1.0), 3.0);
	EMISSION = albedo * glow + mix(albedo, vec3(1.0), 0.5) * edge * sheen * 0.35;
}

void light() {
	float n_dot_l = dot(NORMAL, LIGHT);
	float wrapped = clamp((n_dot_l + wrap) / (1.0 + wrap), 0.0, 1.0);
	vec3 light_in = ATTENUATION * LIGHT_COLOR / PI;
	DIFFUSE_LIGHT += wrapped * light_in;
	// Warm light through thin parts when lit from behind.
	DIFFUSE_LIGHT += vec3(1.0, 0.55, 0.35) * pow(clamp(-n_dot_l, 0.0, 1.0), 2.0) * 0.12 * light_in;
	// Satin highlight.
	vec3 half_dir = normalize(VIEW + LIGHT);
	float spec = pow(clamp(dot(NORMAL, half_dir), 0.0, 1.0), 40.0);
	SPECULAR_LIGHT += spec * gloss * clamp(n_dot_l * 4.0, 0.0, 1.0) * ATTENUATION * LIGHT_COLOR;
}
