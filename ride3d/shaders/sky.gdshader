shader_type sky;

#include "res://shaders/common.gdshaderinc"

uniform vec3 zenith : source_color = vec3(0.16, 0.38, 0.76);
uniform vec3 horizon : source_color = vec3(0.68, 0.80, 0.92);
uniform vec3 below : source_color = vec3(0.30, 0.40, 0.48);
uniform bool cheap = false;   // phones: 2-octave clouds

void sky() {
	vec3 d = EYEDIR;
	float h = d.y;
	vec3 col = mix(horizon, zenith, pow(clamp(h, 0.0, 1.0), 0.45));
	if (h < 0.0) {
		col = mix(horizon, below, clamp(-h * 5.0, 0.0, 1.0));
	}

	float sd = max(dot(d, LIGHT0_DIRECTION), 0.0);
	vec3 sun = LIGHT0_COLOR * LIGHT0_ENERGY;
	col += sun * (pow(sd, 6.0) * 0.12 + pow(sd, 90.0) * 0.35);

	if (h > 0.0) {
		vec2 uv = d.xz / (h + 0.06) * 0.55;
		vec2 q = uv * 1.3 + vec2(3.1, 7.4);
		float c = cheap ? (vnoise(q) * 0.66 + vnoise(q * 2.03) * 0.34) : fbm2(q);
		float cover = smoothstep(0.50, 0.72, c) * smoothstep(0.0, 0.18, h);
		float shade = cheap ? vnoise(uv * 2.6) : fbm2(uv * 2.6 + vec2(1.7, 0.3));
		vec3 cloud = mix(vec3(0.70, 0.74, 0.80), vec3(1.05, 1.04, 1.02), smoothstep(0.35, 0.7, shade));
		cloud += sun * pow(sd, 12.0) * 0.25;
		col = mix(col, cloud, cover * 0.92);
	}

	if (!AT_CUBEMAP_PASS) {
		col += sun * smoothstep(0.99955, 0.9998, sd) * 18.0;
	}
	COLOR = col;
}
