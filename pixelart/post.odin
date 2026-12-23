package pixelart

// Pixel-art post pass: a GPU port of src/render/post.js from
// https://github.com/cobanov/pixelart-gaussiansplat
//
// The scene is rendered at `ss` times the art resolution into an RGBA target
// with premultiplied alpha (transparent where nothing was drawn). This pass
// is one fragment shader that resolves it into pixel art:
//
//   1. Supersample: each art pixel reads 2x2 source texels (ss = 2).
//   2. Coverage: a texel is solid at alpha >= 0.95; an art pixel belongs to
//      the object when at least 2 of its 4 texels are solid.
//   3. Palette vote: every solid texel snaps to its nearest palette colour and
//      the pixel takes the majority. Solid pixels never take the background.
//   4. Outline ("ink"): solid pixels with 1-3 solid neighbours take a darker
//      shade of their own colour. The screen edge is not an outline.
//   5. Haze: translucent light over the background is blended and matched in
//      OKLab with a hue penalty; below 30% opacity it is dropped.
//
// With dither > 0 colours are averaged and dithered between the two nearest
// palette colours (Bayer). With crisp off, splats are soft Gaussians that were
// blended in the scene pass and the result is simply snapped to the palette.
//
// reference.odin is the same on the CPU, and `sandtable --check` holds the
// shader against it.

import "core:fmt"

import "vendor:wgpu"

import "../../owgpu/gpu"

MAX_COLOURS :: 64

Settings :: struct {
	quant:   bool, // snap to the palette
	crisp:   bool, // hard-edged splats; off = soft Gaussians
	outline: bool, // darker ink on silhouette pixels
	ss:      i32,  // 1 or 2 source texels per art pixel, per side
	dither:  f32,  // 0 = off
	grade:   f32,  // Commandos colour grade strength, 0 = off
}

// The palette as the shader wants it. Entries before `surface` may colour
// solid things; the rest only translucent light.
Palette :: struct {
	colours:    [MAX_COLOURS][3]f32,
	count:      int,
	surface:    int,
	background: [3]f32,
}

@(private)
Params :: struct {
	low_res:      [2]f32,
	ss:           f32,
	outline:      f32,
	quantise:     f32,
	dither:       f32,
	crisp:        f32,
	grade:        f32,
	palette_size: u32,
	surface_size: u32,
	_pad:         [2]u32,
	background:   [4]f32,
	palette:      [MAX_COLOURS][4]f32,
}
#assert(size_of(Params) == 64 + 16 * MAX_COLOURS)

Post :: struct {
	palette:  Palette,
	module:   wgpu.ShaderModule,
	pipeline: wgpu.RenderPipeline,
	bgl:      wgpu.BindGroupLayout,
	params:   wgpu.Buffer,
}

POST_WGSL :: `
struct Params {
	low_res: vec2<f32>,  // art pixels
	ss: f32,             // source texels per art pixel, per side (1 or 2)
	outline: f32,
	quantise: f32,
	dither: f32,
	crisp: f32,
	grade: f32,          // Commandos colour grade strength, 0 = off
	palette_size: u32,
	surface_size: u32,   // entries before this may colour surfaces; the rest only translucent light
	background: vec4<f32>,
	palette: array<vec4<f32>, 64>,
}
@group(0) @binding(0) var<uniform> P: Params;
@group(0) @binding(1) var image: texture_2d<f32>; // supersampled splat render, premultiplied alpha

const SOLID_ALPHA = 0.95;

@vertex
fn vs_main(@builtin(vertex_index) i: u32) -> @builtin(position) vec4<f32> {
	let p = vec2<f32>(f32((i << 1u) & 2u), f32(i & 2u));
	return vec4<f32>(p * 2.0 - 1.0, 0.0, 1.0);
}

// 4x4 ordered dither threshold in (0, 1)
fn bayer(p: vec2<i32>) -> f32 {
	var m = array<f32, 16>(
		0.0, 8.0, 2.0, 10.0,
		12.0, 4.0, 14.0, 6.0,
		3.0, 11.0, 1.0, 9.0,
		15.0, 7.0, 13.0, 5.0);
	return (m[(p.x & 3) + (p.y & 3) * 4] + 0.5) / 16.0;
}

// Commandos grade: muted, cool shadows, warm highlights, olive-khaki mid-tones
fn grade_col(c: vec3<f32>) -> vec3<f32> {
	let l = dot(c, vec3<f32>(0.30, 0.59, 0.11));
	var x = l + (c - l) * 0.55;
	x *= mix(vec3<f32>(0.90, 0.97, 1.08), vec3<f32>(1.08, 1.00, 0.84), smoothstep(0.15, 0.75, l));
	let m = clamp(1.0 - abs(l - 0.45) * 2.5, 0.0, 1.0);
	x = mix(x, x * vec3<f32>(1.0, 1.05, 0.78), m * 0.35);
	x = (x - 0.5) * 1.1 + 0.5;
	return mix(c, clamp(x, vec3<f32>(0.0), vec3<f32>(1.0)), P.grade);
}

// One source texel, premultiplied, rows counted from the bottom as cells are
// (fs_main). The scene target already holds display-space colours. Every read
// goes through here, so the grade reaches the vote, ink, dither and haze alike.
fn texel(t: vec2<i32>) -> vec4<f32> {
	var s = textureLoad(image, vec2<i32>(t.x, i32(P.low_res.y * P.ss) - 1 - t.y), 0);
	if (P.grade > 0.0 && s.a > 1e-4) { s = vec4<f32>(grade_col(s.rgb / s.a) * s.a, s.a); }
	return s;
}

// share of an art pixel's samples covered by something opaque
fn coverage(cell: vec2<i32>) -> f32 {
	if (cell.x < 0 || cell.y < 0 || cell.x >= i32(P.low_res.x) || cell.y >= i32(P.low_res.y)) { return 1.0; } // the screen edge is not an outline
	if (P.ss < 1.5) { return step(SOLID_ALPHA, texel(cell).a); }
	let t = cell * 2;
	return 0.25 * (step(SOLID_ALPHA, texel(t).a) + step(SOLID_ALPHA, texel(t + vec2<i32>(1, 0)).a)
	             + step(SOLID_ALPHA, texel(t + vec2<i32>(0, 1)).a) + step(SOLID_ALPHA, texel(t + vec2<i32>(1, 1)).a));
}

fn is_background(i: u32) -> bool { return distance(P.palette[i].rgb, P.background.rgb) < 0.004; }

// how far apart two colours look: each channel by how bright it looks
fn apart(e: vec3<f32>) -> f32 {
	let w = e * vec3<f32>(0.30, 0.59, 0.11);
	return dot(w, w) + 0.25 * dot(e, e);
}

// nearest palette entry; solid pixels never take the background colour
fn nearest(c: vec3<f32>, solid: bool) -> i32 {
	var best = 0;
	var bd = 1e9;
	for (var i = 0u; i < P.surface_size; i++) {
		if (solid && P.palette_size > 1u && is_background(i)) { continue; }
		let d = apart(c - P.palette[i].rgb);
		if (d < bd) { bd = d; best = i32(i); }
	}
	return best;
}

// translucent light over the background: the palette colour nearest the
// blend in OKLab, kept in the light's own hue
fn oklab(rgb: vec3<f32>) -> vec3<f32> {
	let c = pow(max(rgb, vec3<f32>(0.0)), vec3<f32>(2.2));
	let lms = pow(vec3<f32>(0.4122214708 * c.r + 0.5363325363 * c.g + 0.0514459929 * c.b,
	                        0.2119034982 * c.r + 0.6806995451 * c.g + 0.1073969566 * c.b,
	                        0.0883024619 * c.r + 0.2817188376 * c.g + 0.6299787005 * c.b) + 1e-9, vec3<f32>(1.0 / 3.0));
	return vec3<f32>(0.2104542553 * lms.x + 0.793617785 * lms.y - 0.0040720468 * lms.z,
	                 1.9779984951 * lms.x - 2.428592205 * lms.y + 0.4505937099 * lms.z,
	                 0.0259040371 * lms.x + 0.7827717662 * lms.y - 0.808675766 * lms.z);
}
fn hue_dir(lab: vec3<f32>) -> vec2<f32> { return lab.yz / (length(lab.yz) + 0.035); }
fn haze(light: vec3<f32>, a: f32) -> vec3<f32> {
	if (a < 0.3) { return P.background.rgb; }
	let t = oklab(mix(P.background.rgb, light, min(1.0, a * 1.6)));
	let h = hue_dir(oklab(light));
	var best = P.background.rgb;
	var bd = 1e9;
	for (var i = 0u; i < P.palette_size; i++) {
		let p = oklab(P.palette[i].rgb);
		let e = t - p;
		let dh = hue_dir(p) - h;
		let d = 1.4 * e.x * e.x + dot(e.yz, e.yz) + select(0.12 * dot(dh, dh), 0.0, is_background(i));
		if (d < bd) { bd = d; best = P.palette[i].rgb; }
	}
	return best;
}

fn snap_dither(col: vec3<f32>, cell: vec2<i32>, solid: bool) -> vec3<f32> {
	var c1 = col;
	var c2 = col;
	var d1 = 1e9;
	var d2 = 1e9;
	for (var i = 0u; i < P.surface_size; i++) {
		if (solid && P.palette_size > 1u && is_background(i)) { continue; }
		let d = apart(col - P.palette[i].rgb);
		if (d < d1) { d2 = d1; c2 = c1; d1 = d; c1 = P.palette[i].rgb; }
		else if (d < d2) { d2 = d; c2 = P.palette[i].rgb; }
	}
	let axis = c2 - c1;
	let t = clamp(dot(col - c1, axis) / max(dot(axis, axis), 1e-5), 0.0, 0.5);
	return select(c1, c2, bayer(cell) < t * P.dither);
}

// a darker shade of a colour, never so dark that it vanishes into the background
fn ink(body: vec3<f32>) -> vec3<f32> {
	var tone = body * 0.64;
	tone = min(vec3<f32>(1.0), tone * max(1.0, 0.12 / max(dot(tone, vec3<f32>(0.30, 0.55, 0.15)), 0.001)));
	return mix(body, tone, 0.65);
}

@fragment
fn fs_main(@builtin(position) pos: vec4<f32>) -> @location(0) vec4<f32> {
	// which art pixel (this pass renders 1:1 into the art target), rows from
	// the bottom: the dither's pattern and a tied vote go by it, and levels
	// were tuned on OpenGL's rows
	let cell = vec2<i32>(i32(pos.x), i32(P.low_res.y) - 1 - i32(pos.y));
	let n = select(4, 1, P.ss < 1.5);
	var smp: array<vec4<f32>, 4>;
	var sum = vec4<f32>(0.0);
	var solid_sum = vec4<f32>(0.0);
	for (var i = 0; i < n; i++) {
		if (n == 1) { smp[i] = texel(cell); }
		else { smp[i] = texel(cell * 2 + vec2<i32>(i & 1, i >> 1u)); }
		sum += smp[i];
		if (smp[i].a > SOLID_ALPHA) { solid_sum += vec4<f32>(smp[i].rgb / smp[i].a, 1.0); }
	}
	sum /= f32(n);
	let cov = solid_sum.a / f32(n);
	let bg = P.background.rgb;
	var col: vec3<f32>;

	if (P.crisp < 0.5) {
		// soft Gaussians: plain blending over the background
		col = sum.rgb + bg * (1.0 - clamp(sum.a, 0.0, 1.0));
		if (P.quantise > 0.5) {
			if (P.dither > 0.0) { col = snap_dither(col, cell, false); }
			else { col = P.palette[nearest(col, false)].rgb; }
		}
	} else if (cov >= 0.5) {
		// the object. Its colour: the palette colour most samples snap to
		col = solid_sum.rgb / solid_sum.a;
		var edge = false;
		if (P.outline > 0.5) {
			var around = 0;
			if (coverage(cell + vec2<i32>(1, 0)) >= 0.5) { around++; }
			if (coverage(cell - vec2<i32>(1, 0)) >= 0.5) { around++; }
			if (coverage(cell + vec2<i32>(0, 1)) >= 0.5) { around++; }
			if (coverage(cell - vec2<i32>(0, 1)) >= 0.5) { around++; }
			edge = around > 0 && around < 4; // isolated dots keep their colour
		}
		if (P.quantise > 0.5 && P.dither <= 0.0) {
			var lab = array<i32, 4>(-1, -1, -1, -1);
			for (var i = 0; i < n; i++) {
				if (smp[i].a > SOLID_ALPHA) { lab[i] = nearest(smp[i].rgb / smp[i].a, true); }
			}
			var best = -1;
			var score = 0;
			for (var i = 0; i < 4; i++) {
				if (lab[i] < 0) { continue; }
				var votes = 0;
				for (var j = 0; j < 4; j++) { if (lab[j] == lab[i]) { votes++; } }
				if (votes > score) { score = votes; best = lab[i]; }
			}
			col = P.palette[best].rgb;
			if (edge) { col = P.palette[nearest(ink(col), true)].rgb; }
		} else {
			if (edge) { col = ink(col); }
			if (P.quantise > 0.5) {
				if (edge) { col = P.palette[nearest(col, true)].rgb; }
				else { col = snap_dither(col, cell, true); }
			}
		}
	} else {
		// background, with whatever translucent light lies over it
		let a = clamp(sum.a, 0.0, 1.0);
		col = bg * (1.0 - a) + sum.rgb;
		if (P.quantise > 0.5) {
			if (P.dither > 0.0) { col = snap_dither(col, cell, false); }
			else { col = haze(sum.rgb / max(a, 1e-4), a); }
		}
	}
	return vec4<f32>(col, 1.0);
}
`

post_init :: proc(g: ^gpu.Device) -> (p: Post, ok: bool) {
	p.module, p.pipeline = full_target_pipeline(g, "post", POST_WGSL)
	if p.pipeline == nil do return p, false
	p.bgl = wgpu.RenderPipelineGetBindGroupLayout(p.pipeline, 0)
	p.params = wgpu.DeviceCreateBuffer(g.device, &{label = "post params", usage = {.Uniform, .CopyDst}, size = size_of(Params)})
	return p, true
}

post_destroy :: proc(p: ^Post) {
	gpu.release_buffer(p.params)
	if p.bgl != nil do wgpu.BindGroupLayoutRelease(p.bgl)
	if p.pipeline != nil do wgpu.RenderPipelineRelease(p.pipeline)
	if p.module != nil do wgpu.ShaderModuleRelease(p.module)
	p^ = {}
}

// `surface` colours may colour solid objects; `glow` colours are appended after
// them and may only be taken by translucent light. Duplicates are dropped and
// the list is capped at MAX_COLOURS, like setPalette in the original.
palette_of :: proc(surface, glow: [][4]u8, background: [4]u8) -> (p: Palette) {
	add :: proc(p: ^Palette, seen: ^[MAX_COLOURS][3]u8, c: [4]u8) {
		if p.count >= MAX_COLOURS do return
		for s in seen[:p.count] do if s == c.rgb do return
		seen[p.count] = c.rgb
		p.colours[p.count] = unit(c)
		p.count += 1
	}
	unit :: proc(c: [4]u8) -> [3]f32 {return {f32(c.r), f32(c.g), f32(c.b)} / 255}
	seen: [MAX_COLOURS][3]u8
	for c in surface do add(&p, &seen, c)
	p.surface = p.count
	for c in glow do add(&p, &seen, c)
	p.background = unit(background)
	return
}

// Resolves `src` (the scene at s.ss times art_w x art_h, premultiplied alpha)
// into `dst`, which is art_w x art_h and of the surface's format. Once a
// submit: its parameters are written once.
post_encode :: proc(g: ^gpu.Device, p: ^Post, enc: wgpu.CommandEncoder, src, dst: wgpu.TextureView, art_w, art_h: i32, s: Settings) {
	params := Params{
		low_res      = {f32(art_w), f32(art_h)},
		ss           = f32(s.ss),
		outline      = 1 if s.outline else 0,
		quantise     = 1 if s.quant else 0,
		crisp        = 1 if s.crisp else 0,
		dither       = s.dither,
		grade        = s.grade,
		palette_size = u32(p.palette.count),
		surface_size = u32(p.palette.surface),
	}
	params.background.rgb = p.palette.background
	for c, i in p.palette.colours do params.palette[i].rgb = c
	wgpu.QueueWriteBuffer(g.queue, p.params, 0, &params, size_of(params))
	e := [2]wgpu.BindGroupEntry{
		{binding = 0, buffer = p.params, size = size_of(Params)},
		{binding = 1, textureView = src},
	}
	draw_full(g, enc, "post", p.pipeline, p.bgl, e[:], dst)
}

// ---- both passes: one triangle over the whole target -----------------------

@(private)
full_target_pipeline :: proc(g: ^gpu.Device, label, code: string) -> (module: wgpu.ShaderModule, pipeline: wgpu.RenderPipeline) {
	module = wgpu.DeviceCreateShaderModule(g.device, &{label = label, nextInChain = &wgpu.ShaderSourceWGSL{sType = .ShaderSourceWGSL, code = code}})
	pipeline = wgpu.DeviceCreateRenderPipeline(g.device, &{
		label = label,
		vertex = {module = module, entryPoint = "vs_main"},
		fragment = &{
			module = module, entryPoint = "fs_main", targetCount = 1,
			targets = &wgpu.ColorTargetState{format = g.config.format, writeMask = wgpu.ColorWriteMaskFlags_All},
		},
		primitive = {topology = .TriangleList},
		multisample = {count = 1, mask = 0xFFFFFFFF},
	})
	if pipeline == nil do fmt.eprintfln("%s: no pipeline (the error is printed above)", label)
	return
}

@(private)
draw_full :: proc(g: ^gpu.Device, enc: wgpu.CommandEncoder, label: string, pipeline: wgpu.RenderPipeline, bgl: wgpu.BindGroupLayout, entries: []wgpu.BindGroupEntry, dst: wgpu.TextureView) {
	group := wgpu.DeviceCreateBindGroup(g.device, &{label = label, layout = bgl, entryCount = uint(len(entries)), entries = raw_data(entries)})
	defer wgpu.BindGroupRelease(group)
	pass := wgpu.CommandEncoderBeginRenderPass(enc, &{
		label = label,
		colorAttachmentCount = 1,
		colorAttachments = &wgpu.RenderPassColorAttachment{view = dst, loadOp = .Clear, storeOp = .Store, depthSlice = wgpu.DEPTH_SLICE_UNDEFINED, clearValue = {0, 0, 0, 1}},
	})
	defer wgpu.RenderPassEncoderRelease(pass)
	wgpu.RenderPassEncoderSetPipeline(pass, pipeline)
	wgpu.RenderPassEncoderSetBindGroup(pass, 0, group)
	wgpu.RenderPassEncoderDraw(pass, 3, 1, 0, 0)
	wgpu.RenderPassEncoderEnd(pass)
}
