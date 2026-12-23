package main

// The passes a frame goes through, made once with the window:
//
//   the scene   objects, grey-box, map (owgpu's draw/solid.odin), then the
//               splats (splat.odin), into one target at ss x the art's size
//   post        the scene resolved to pixel art (pixelart/post.odin)
//   upscale     the art over the window (pixelart/upscale.odin)
//   canvas      outlines and panels over that, at the screen's own resolution
//               (owgpu's draw/canvas.odin)
//
// All of it is WebGPU, through owgpu's device and window.

import "vendor:wgpu"

import "../../osplat/cpu"
import "../../owgpu/gpu"
import "../../owgpu/draw"
import "../../osplat/render"

import "../pixelart"

Mat4 :: cpu.Mat4

Draw :: struct {
	g:       ^gpu.Device,
	solid:   draw.Solid,
	canvas:  draw.Canvas,
	post:    pixelart.Post,
	upscale: pixelart.Upscale,
	scene:   draw.Target, // colour and depth, ss x the art
	art:     draw.Target, // what post makes of it; its depth is not used
	timer:   render.Gpu_Timer,  // for the speed test
}

draw_init :: proc(d: ^Draw, g: ^gpu.Device) -> (ok: bool) {
	d.g = g
	d.solid = draw.solid_init(g) or_return
	d.canvas = draw.canvas_init(g) or_return
	d.post = pixelart.post_init(g) or_return
	d.upscale = pixelart.upscale_init(g) or_return
	render.timer_init(g, &d.timer)
	return gpu.errors == 0 // a shader that does not compile is one, and printed
}

draw_destroy :: proc(d: ^Draw) {
	render.timer_destroy(&d.timer)
	draw.target_destroy(&d.art)
	draw.target_destroy(&d.scene)
	pixelart.upscale_destroy(&d.upscale)
	pixelart.post_destroy(&d.post)
	draw.canvas_destroy(&d.canvas)
	draw.solid_destroy(&d.solid)
	d^ = {}
}

// Begins the scene pass: the target empty (transparent, so post reads what is
// covered from its alpha), nothing in front.
scene_begin :: proc(d: ^Draw, enc: wgpu.CommandEncoder, art_w, art_h, ss: i32) -> wgpu.RenderPassEncoder {
	draw.target_ensure(d.g, &d.scene, u32(art_w * ss), u32(art_h * ss))
	draw.target_ensure(d.g, &d.art, u32(art_w), u32(art_h))
	return wgpu.CommandEncoderBeginRenderPass(enc, &{
		label = "scene",
		timestampWrites = render.timer_writes(&d.timer, .Draw),
		colorAttachmentCount = 1,
		colorAttachments = &wgpu.RenderPassColorAttachment{view = d.scene.color_view, loadOp = .Clear, storeOp = .Store, depthSlice = wgpu.DEPTH_SLICE_UNDEFINED},
		depthStencilAttachment = &wgpu.RenderPassDepthStencilAttachment{view = d.scene.depth.view, depthLoadOp = .Clear, depthStoreOp = .Discard, depthClearValue = 1},
	})
}

scene_end :: proc(pass: wgpu.RenderPassEncoder) {
	wgpu.RenderPassEncoderEnd(pass)
	wgpu.RenderPassEncoderRelease(pass)
}
