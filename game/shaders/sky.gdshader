// A warm evening sky, after Peccy in Seattle's sky dome:
//   - a gradient from horizon to zenith, with a thin bright haze band
//   - a soft glow around the sun, a warmer horizon on the sun's side, a sun disc
//   - drifting clouds, lit gold on the side facing the sun
//   - below the horizon it fades to the ground colour. The horizon colour is
//     also the fog colour, so far geometry melts into the sky.
// The zenith stays grey-lavender on purpose: GI is told to find a BLUE ring
// in the sky, so the sky itself must not be blue.
shader_type sky;

#include "res://shaders/noise.gdshaderinc"

uniform vec3 zenith : source_color = vec3(0.42, 0.44, 0.55);
uniform vec3 horizon : source_color = vec3(0.93, 0.78, 0.66);
uniform vec3 ground : source_color = vec3(0.30, 0.28, 0.27);
uniform float haze_band = 0.14;
uniform float sun_glow = 1.0;
uniform float sun_size = 0.012;
uniform float cloud_cover = 0.5;    // 0 = clear, 1 = overcast
uniform float cloud_speed = 0.004;

void sky() {
	vec3 d = EYEDIR;
	float up = max(d.y, 0.0);
	vec3 col = mix(horizon, zenith, pow(up, 0.5));
	col += (horizon - zenith * 0.5) * haze_band * exp(-up * 16.0);

	float toward_sun = max(dot(d, LIGHT0_DIRECTION), 0.0);
	vec3 sun = LIGHT0_COLOR * LIGHT0_ENERGY;
	col += sun * sun_glow * (0.01 * pow(toward_sun, 3.0) + 0.06 * pow(toward_sun, 24.0) + 0.3 * pow(toward_sun, 220.0));
	col += vec3(1.0, 0.45, 0.18) * 0.08 * pow(toward_sun, 4.0) * exp(-up * 6.0);
	float angle = acos(clamp(dot(d, LIGHT0_DIRECTION), -1.0, 1.0));
	float disc = 1.0 - smoothstep(sun_size * 0.8, sun_size, angle);
	col += sun * 6.0 * disc * (1.0 - 0.4 * angle / sun_size);

	if (d.y > 0.0) {
		// Clouds on a flat layer overhead, seen in perspective.
		vec2 uv = d.xz / (d.y + 0.1) * 0.5 + TIME * cloud_speed * vec2(1.0, 0.35);
		float c = fbm(uv * 1.3);
		float cover = smoothstep(1.0 - cloud_cover - 0.05, 1.0 - cloud_cover + 0.3, c);
		// Lit side: sample a little toward the sun; thinner there means brighter.
		float toward = fbm(uv * 1.3 + LIGHT0_DIRECTION.xz * 0.06);
		float lit = clamp(0.55 + (c - toward) * 4.0, 0.0, 1.0);
		vec3 shadow_col = mix(zenith, vec3(0.55, 0.52, 0.58), 0.6);
		vec3 lit_col = mix(horizon, vec3(1.0, 0.93, 0.85), 0.5) + sun * 0.08 * pow(toward_sun, 6.0);
		vec3 cloud = mix(shadow_col, lit_col, lit);
		float fade = smoothstep(0.0, 0.12, d.y);     // thin out toward the horizon
		col = mix(col, cloud, cover * fade * 0.92);
		// A second, higher and thinner layer of streaky clouds, rimmed with warm light.
		vec2 uv2 = d.xz / (d.y + 0.25) * 0.9 + TIME * cloud_speed * 0.6 * vec2(1.0, -0.2);
		float c2 = fbm(vec2(uv2.x * 0.7, uv2.y * 2.2));
		float thin = smoothstep(0.5, 0.8, c2) * 0.45 * smoothstep(0.05, 0.3, d.y);
		vec3 rim = mix(vec3(0.85, 0.78, 0.8), vec3(1.0, 0.8, 0.55), pow(toward_sun, 3.0));
		col = mix(col, rim, thin);
	}

	if (d.y < 0.0) {
		col = mix(horizon, ground, pow(-d.y, 0.35));
	}
	COLOR = col;
}
