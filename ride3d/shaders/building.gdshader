shader_type spatial;
render_mode cull_disabled;

#include "res://shaders/common.gdshaderinc"

// Walls: COLOR.rgb = siding colour, COLOR.a = window style (0 none, 0.5 house, 1 commercial).
// UV.x = metres along the wall, UV.y = metres above the building's base.
// Roofs (is_roof): COLOR.rgb = roof colour, COLOR.a = 1 shingles / 0 flat gravel,
// UV.x = metres along the ridge, UV.y = metres down the slope.
uniform bool is_roof = false;

varying vec3 wpos;

void vertex() {
	wpos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

void fragment() {
	vec3 base = COLOR.rgb;
	float style = COLOR.a;
	float n = vnoise(wpos.xz * 3.0 + wpos.y);
	if (is_roof) {
		if (style > 0.5) {
			float row = floor(UV.y / 0.33);
			float fy = fract(UV.y / 0.33);
			float tab = fract(UV.x / 0.95 + row * 0.5);
			float shade = hash12(vec2(floor(UV.x / 0.95 + row * 0.5), row));
			vec3 c = base * (0.8 + 0.35 * shade) * (0.9 + 0.2 * n);
			c *= mix(0.55, 1.0, smoothstep(0.0, 0.12, fy));          // row shadow line
			c *= mix(0.75, 1.0, smoothstep(0.0, 0.03, tab) * smoothstep(1.0, 0.97, tab));
			ALBEDO = c;
			ROUGHNESS = 0.9;
		} else {
			ALBEDO = base * (0.8 + 0.3 * vnoise(wpos.xz * 6.0));
			ROUGHNESS = 0.95;
		}
		SPECULAR = 0.25;
	} else {
		// horizontal lap siding
		float lap = fract(UV.y / 0.18);
		vec3 c = base * (0.86 + 0.14 * smoothstep(0.0, 0.25, lap)) * (0.94 + 0.1 * n);
		if (UV.y < 0.0) {
			c = vec3(0.55, 0.54, 0.5) * (0.85 + 0.2 * n);   // concrete foundation below grade
		}
		float rough = 0.8;
		if (style > 0.25 && UV.y > 0.3) {
			float floor_h = style > 0.75 ? 4.0 : 3.0;
			float fy = mod(UV.y, floor_h);
			float spacing = style > 0.75 ? 2.6 : 4.6;
			float fx = mod(UV.x + 1.3, spacing) - spacing * 0.5;
			float ww = style > 0.75 ? 1.7 : 1.05;
			float y0 = style > 0.75 ? 0.9 : 1.0;
			float y1 = style > 0.75 ? 3.2 : 2.35;
			float inside = step(abs(fx), ww * 0.5) * step(y0, fy) * step(fy, y1);
			float frame = step(abs(fx), ww * 0.5 + 0.09) * step(y0 - 0.09, fy) * step(fy, y1 + 0.09);
			c = mix(c, vec3(0.93, 0.92, 0.88), frame);
			vec3 glass = mix(vec3(0.05, 0.07, 0.09), vec3(0.25, 0.32, 0.38), smoothstep(y0, y1, fy));
			c = mix(c, glass, inside);
			rough = mix(rough, 0.08, inside);
			// mullion cross on house windows
			if (style < 0.75) {
				float mull = (step(abs(fx), 0.025) + step(abs(fy - (y0 + y1) * 0.5), 0.025)) * inside;
				c = mix(c, vec3(0.93, 0.92, 0.88), clamp(mull, 0.0, 1.0));
			}
		}
		ALBEDO = c;
		ROUGHNESS = rough;
		SPECULAR = 0.4;
	}
}
