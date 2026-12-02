shader_type spatial;
render_mode cull_disabled;

#include "res://shaders/common.gdshaderinc"

// UV.x: 0..1 across the road (left to right), UV.y: metres along the route.
uniform int surface_kind = 0; // 0 asphalt, 1 timber deck, 2 concrete
uniform int markings = 1;
uniform bool cheap = false;     // asphalt: 1 = edge lines + centre dashes, 0 = none (curb & gutter instead)

varying vec3 wpos;

void vertex() {
	wpos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

float band(float x, float lo, float hi, float aa) {
	return smoothstep(lo - aa, lo + aa, x) * (1.0 - smoothstep(hi - aa, hi + aa, x));
}

void fragment() {
	float u = UV.x;
	float v = UV.y;
	if (surface_kind == 0) {
		float n = vnoise(wpos.xz * 9.0) * 0.5 + vnoise(wpos.xz * 45.0) * 0.5;
		float patch = cheap ? 0.0 : smoothstep(0.62, 0.8, fbm2(wpos.xz * 0.08));
		vec3 asphalt = mix(vec3(0.115, 0.115, 0.12), vec3(0.085, 0.085, 0.09), patch) * (0.75 + 0.5 * n);
		float wear = exp(-pow((u - 0.30) * 11.0, 2.0)) + exp(-pow((u - 0.70) * 11.0, 2.0));
		asphalt *= 1.0 - wear * 0.10;
		float aa = fwidth(u) * 1.5;
		float edge = band(u, 0.02, 0.04, aa) + band(u, 0.96, 0.98, aa);
		float dash = band(u, 0.493, 0.507, aa) * step(fract(v / 10.0), 0.45);
		float paint = clamp(edge + dash, 0.0, 1.0) * (0.75 + 0.25 * n) * float(markings);
		vec3 col = mix(asphalt, vec3(0.88, 0.88, 0.84), paint);
		if (markings == 0) {
			// residential: concrete curb & gutter along both edges, slight crown darkening
			float gutter = 1.0 - smoothstep(0.045, 0.06, min(u, 1.0 - u));
			col = mix(col, vec3(0.62, 0.61, 0.57) * (0.85 + 0.2 * n), gutter);
			paint = gutter * 0.5;
		}
		ALBEDO = col;
		ROUGHNESS = mix(0.88 - wear * 0.12, 0.6, paint);
		SPECULAR = 0.4;
	} else if (surface_kind == 2) {
		float n = vnoise(wpos.xz * 7.0) * 0.6 + vnoise(wpos.xz * 30.0) * 0.4;
		float joint = 1.0 - smoothstep(0.0, 0.04, abs(fract(v / 3.0) - 0.5) * 2.0 - 0.96);
		ALBEDO = vec3(0.66, 0.65, 0.61) * (0.85 + 0.25 * n) * mix(1.0, 0.7, step(0.985, abs(fract(v / 3.0) - 0.5) * 2.0));
		ROUGHNESS = 0.85;
		SPECULAR = 0.35;
		float _j = joint;
	} else {
		float plank_w = 0.22;
		float id = floor(v / plank_w);
		float f = fract(v / plank_w);
		float h = hash12(vec2(id, 3.7));
		vec3 wood = mix(vec3(0.50, 0.37, 0.25), vec3(0.70, 0.56, 0.40), h);
		wood = mix(wood, vec3(0.50, 0.48, 0.44), smoothstep(0.55, 0.9, hash12(vec2(id, 9.1))) * 0.5);
		float grain = vnoise(vec2(u * 60.0 + h * 13.0, f * 3.0 + id));
		wood *= 0.82 + 0.3 * grain;
		float gap = smoothstep(0.0, 0.05, f) * (1.0 - smoothstep(0.95, 1.0, f));
		wood *= mix(0.35, 1.0, gap);
		float nail = step(length(vec2((fract(u * 8.0) - 0.5) * 1.6, f - 0.5)), 0.06);
		wood = mix(wood, vec3(0.2), nail * 0.6);
		ALBEDO = wood;
		ROUGHNESS = 0.8;
		SPECULAR = 0.3;
	}
}
