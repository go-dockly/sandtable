package pixelart

// Draws the art at a fractional scale with every art pixel the same size:
// nearest inside a pixel, a one-screen-pixel blend across its edges (the
// texture is filtered bilinear for that). At a whole scale it is nearest.
// Where the art does not reach, the window is black.

import "vendor:wgpu"

import "../../owgpu/gpu"

UPSCALE_WGSL :: `
struct Params {
	origin: vec2<f32>, // the art's top left corner, target pixels
	scale: f32,        // target pixels per art pixel
	_pad: f32,
}
@group(0) @binding(0) var<uniform> P: Params;
@group(0) @binding(1) var image: texture_2d<f32>;
@group(0) @binding(2) var samp: sampler;

@vertex
fn vs_main(@builtin(vertex_index) i: u32) -> @builtin(position) vec4<f32> {
	let p = vec2<f32>(f32((i << 1u) & 2u), f32(i & 2u));
	return vec4<f32>(p * 2.0 - 1.0, 0.0, 1.0);
}

@fragment
fn fs_main(@builtin(position) pos: vec4<f32>) -> @location(0) vec4<f32> {
	let size = vec2<f32>(textureDimensions(image));
	let pix = (pos.xy - P.origin) / P.scale;
	if (any(pix < vec2<f32>(0.0)) || any(pix >= size)) { return vec4<f32>(0.0, 0.0, 0.0, 1.0); }
	let seam = floor(pix + 0.5);
	let at = seam + clamp((pix - seam) * P.scale, vec2<f32>(-0.5), vec2<f32>(0.5));
	return vec4<f32>(textureSampleLevel(image, samp, at / size, 0.0).rgb, 1.0);
}
`

Upscale :: struct {
	module:   wgpu.ShaderModule,
	pipeline: wgpu.RenderPipeline,
	bgl:      wgpu.BindGroupLayout,
	params:   wgpu.Buffer,
	sampler:  wgpu.Sampler,
}

upscale_init :: proc(g: ^gpu.Device) -> (u: Upscale, ok: bool) {
	u.module, u.pipeline = full_target_pipeline(g, "art upscale", UPSCALE_WGSL)
	if u.pipeline == nil do return u, false
	u.bgl = wgpu.RenderPipelineGetBindGroupLayout(u.pipeline, 0)
	u.params = wgpu.DeviceCreateBuffer(g.device, &{label = "art upscale params", usage = {.Uniform, .CopyDst}, size = 16})
	u.sampler = wgpu.DeviceCreateSampler(g.device, &{label = "art upscale", magFilter = .Linear, minFilter = .Linear, maxAnisotropy = 1})
	return u, true
}

upscale_destroy :: proc(u: ^Upscale) {
	if u.sampler != nil do wgpu.SamplerRelease(u.sampler)
	gpu.release_buffer(u.params)
	if u.bgl != nil do wgpu.BindGroupLayoutRelease(u.bgl)
	if u.pipeline != nil do wgpu.RenderPipelineRelease(u.pipeline)
	if u.module != nil do wgpu.ShaderModuleRelease(u.module)
	u^ = {}
}

// The art over the whole of dst, its top left corner at `origin` and `scale`
// to an art pixel, both in dst's pixels.
upscale_encode :: proc(g: ^gpu.Device, u: ^Upscale, enc: wgpu.CommandEncoder, art, dst: wgpu.TextureView, origin: [2]f32, scale: f32) {
	params := [4]f32{origin.x, origin.y, scale, 0}
	wgpu.QueueWriteBuffer(g.queue, u.params, 0, &params, size_of(params))
	e := [3]wgpu.BindGroupEntry{
		{binding = 0, buffer = u.params, size = 16},
		{binding = 1, textureView = art},
		{binding = 2, sampler = u.sampler},
	}
	draw_full(g, enc, "art upscale", u.pipeline, u.bgl, e[:], dst)
}
