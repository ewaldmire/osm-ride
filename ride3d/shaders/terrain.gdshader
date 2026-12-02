shader_type spatial;
render_mode cull_disabled;

#include "res://shaders/common.gdshaderinc"

uniform bool use_ground_tex = false;
uniform bool cheap = false;   // phones: one noise lookup instead of a dozen per pixel
uniform sampler2D ground_tex : source_color, filter_linear;
uniform vec4 ground_rect = vec4(0.0, 0.0, 1.0, 1.0);   // x0, z0, width, depth in metres
uniform vec3 outside_color : source_color = vec3(0.35, 0.33, 0.22);

varying vec3 wpos;
varying vec3 wnorm;

void vertex() {
	wpos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	wnorm = normalize((MODEL_MATRIX * vec4(NORMAL, 0.0)).xyz);
}

void fragment() {
	vec2 p = wpos.xz;
	float fine = vnoise(p * 1.7);
	float macro = cheap ? 0.5 : fbm2(p * 0.006);
	float mid = cheap ? fine : fbm2(p * 0.05);
	float micro = cheap ? 0.5 : vnoise(p * 9.0);
	float slope = 1.0 - wnorm.y;

	vec3 grass_a = vec3(0.13, 0.24, 0.06);
	vec3 grass_b = vec3(0.25, 0.34, 0.10);
	vec3 dry = vec3(0.47, 0.42, 0.24);
	vec3 grass = mix(grass_a, grass_b, smoothstep(0.3, 0.7, macro));
	grass = mix(grass, dry, smoothstep(0.55, 0.78, mid) * 0.55 + smoothstep(16.0, 34.0, wpos.y) * 0.25);
	grass *= 0.82 + 0.3 * fine;

	vec3 sand = vec3(0.74, 0.66, 0.49) * (0.9 + 0.15 * fine);
	vec3 wet = vec3(0.46, 0.40, 0.30);
	vec3 rock = mix(vec3(0.36, 0.34, 0.31), vec3(0.55, 0.52, 0.47), fine);
	vec3 seabed = vec3(0.50, 0.46, 0.34);

	float sand_line = 1.3 + mid * 1.6;
	vec3 col = mix(sand, grass, smoothstep(sand_line - 0.4, sand_line + 0.4, wpos.y));
	col = mix(wet, col, smoothstep(-0.1, 0.45, wpos.y));
	col = mix(col, rock, smoothstep(0.32, 0.55, slope + (fine - 0.5) * 0.15));
	col = mix(col, seabed * (0.8 + 0.3 * fine), smoothstep(0.0, -1.5, wpos.y));
	col *= 0.88 + 0.24 * micro;

	if (use_ground_tex) {
		vec2 guv = (wpos.xz - ground_rect.xy) / ground_rect.zw;
		vec3 g = outside_color;
		if (guv.x >= 0.0 && guv.y >= 0.0 && guv.x <= 1.0 && guv.y <= 1.0) {
			g = texture(ground_tex, guv).rgb;
		}
		// break up the 2 m texels with grass-scale detail
		g *= 0.78 + 0.3 * fine * (0.7 + 0.6 * micro) + (macro - 0.5) * 0.2;
		col = mix(g, rock, smoothstep(0.45, 0.7, slope));
	}
	ALBEDO = col;
	ROUGHNESS = use_ground_tex ? 0.95 : mix(0.95, 0.55, smoothstep(0.45, -0.2, wpos.y));
	SPECULAR = 0.3;
}
