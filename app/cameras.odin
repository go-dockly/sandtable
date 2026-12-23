package main

import "core:math"
import "core:math/linalg"

import "../../osplat/cpu"
import "../../owgpu/window"

// Where the scene is seen from. y up, looking from position to target.
Camera :: struct {
	position: [3]f32,
	target:   [3]f32,
	fovy:     f32,  // perspective: the vertical field of view, degrees; ortho: the view's height, world units
	ortho:    bool,
}

camera_view :: proc(c: Camera) -> Mat4 {
	return cpu.look_at(c.position, c.target, {0, 1, 0})
}

// Clip depth runs from 0 at near to 1 at far, as WebGPU has it.
camera_projection :: proc(c: Camera, aspect, near, far: f32) -> Mat4 {
	if !c.ortho do return cpu.perspective(c.fovy, aspect, near, far)
	half := [2]f32{c.fovy * 0.5 * aspect, c.fovy * 0.5}
	return cpu.ortho(-half.x, half.x, -half.y, half.y, near, far)
}

// ---------------------------------------------------------------------------
// Game camera: isometric and orthographic, the Commandos view.
//
// Starts at the azimuth/elevation of algo-boyz/commandos camera/isometric.odin.
// The 38 degree tilt is fixed; the view turns around the vertical axis (left-drag,
// sideways swipe, arrow keys for 90 degree steps). Pan: shift+left, right or
// middle drag. R snaps back to 45 degrees.
// It is a separate implementation on purpose: that camera's rebuild() has a
// 30-unit minimum distance and a 10-70 view-height clamp tuned for game metres,
// which would clip a splat capture of arbitrary scale. Here everything scales
// with the cloud's extent.
//
// Two things differ from the commandos pan code, both by my reading of it (not
// run): it scales horizontal pan by the aspect ratio, and it does not divide
// vertical pan by sin(elevation). Either makes the ground drift away from the
// cursor while dragging, so the pan below uses 1 world-unit-per-pixel on screen
// and corrects the vertical term for the tilt.
// ---------------------------------------------------------------------------

ISO_AZIMUTH   :: f32(45)
ISO_ELEVATION :: f32(38)

Iso :: struct {
	target:      [3]f32,
	azimuth:     f32, // degrees
	elevation:   f32, // degrees
	view_height: f32, // world units the window shows vertically: the zoom
	min_height:  f32, // set every frame: the level's zoom-in end
	max_height:  f32,
	framed_height: f32, // view_height when framed: the default pixel section's scale
	distance:    f32, // camera to target; only sets where the near/far planes sit
	dragging:    bool, // since last frame, so the mouse's move is a drag
}

// Fit a cloud: `extent` is its largest robust dimension (see robust_bounds).
iso_frame :: proc(c: ^Iso, center: [3]f32, extent: f32) {
	e := extent if extent > 1e-4 else 1
	c.target = center
	c.azimuth, c.elevation = ISO_AZIMUTH, ISO_ELEVATION
	// a cube of side e projects to about 1.66 e tall at 38 degrees elevation
	c.view_height = e * 1.7
	c.min_height = e * 0.15
	c.max_height = e * 4
	c.framed_height = c.view_height
	c.distance = e * 6
}

iso_camera :: proc(c: Iso) -> Camera {
	az := c.azimuth * math.RAD_PER_DEG
	el := c.elevation * math.RAD_PER_DEG
	horizontal := c.distance * math.cos(el)
	return Camera{
		position = c.target + {horizontal * math.sin(az), c.distance * math.sin(el), horizontal * math.cos(az)},
		target = c.target,
		fovy = c.view_height, // main replaces it with the art target's height
		ortho = true,
	}
}

ISO_DEG_PER_PX    :: f32(0.3) // drag rotation, ~0.005 rad/px like update_orbit
ISO_DEG_PER_WHEEL :: f32(6)   // horizontal two-finger swipe rotation

// screen_h: height of the window in screen pixels
// left_drag: the left press has become a drag (editor.Click). Until then it
// may be a click that places or selects, and the view must not jiggle.
//
// Elevation stays at the Commandos tilt; only the azimuth turns.
//   left-drag                       rotate around the vertical axis
//   shift+left / right / middle-drag pan
//   vertical scroll                 zoom
//   horizontal two-finger swipe     rotate
//   Left / Right arrow              rotate by 90 degrees
// use_mouse: false while the mouse is on the UI's panels.
iso_update :: proc(c: ^Iso, screen_h: f32, left_drag: bool, use_mouse := true) {
	// the axes apart: on a trackpad a sideways swipe must not zoom
	wheel := window.wheel() if use_mouse else {}
	if wheel.y != 0 {
		c.view_height = clamp(c.view_height * (1 - wheel.y * 0.1), c.min_height, c.max_height)
	}
	if wheel.x != 0 {
		c.azimuth += wheel.x * ISO_DEG_PER_WHEEL
	}
	if window.pressed(.LEFT) do c.azimuth -= 90
	if window.pressed(.RIGHT) do c.azimuth += 90

	shift := window.shift_down()
	left := window.button_down(.LEFT)
	pan := use_mouse && ((shift && left) || window.button_down(.RIGHT) || window.button_down(.MIDDLE))
	rotate := use_mouse && left && !shift && left_drag

	if pan || rotate {
		if c.dragging {
			delta := window.mouse_delta()
			if pan {
				per_px := c.view_height / max(screen_h, 1)
				az := c.azimuth * math.RAD_PER_DEG
				el := c.elevation * math.RAD_PER_DEG
				right := [3]f32{math.cos(az), 0, -math.sin(az)}
				forward := [3]f32{-math.sin(az), 0, -math.cos(az)}
				c.target += right * (-delta.x * per_px) + forward * (delta.y * per_px / math.sin(el))
			} else {
				c.azimuth -= delta.x * ISO_DEG_PER_PX
			}
		}
		c.dragging = true
	} else {
		c.dragging = false
	}

	c.azimuth = math.mod(c.azimuth, 360)
}

// ---------------------------------------------------------------------------
// Free orbit camera (perspective), for inspecting a cloud. Unchanged from
// ospz/viewer/main.odin.
// ---------------------------------------------------------------------------

frame_camera :: proc(camera: ^Camera, v: Splat_View) {
	dist := v.extent * 1.6
	if dist < 0.5 do dist = 2
	camera^ = {
		position = v.center + {dist, dist * 0.45, dist},
		target   = v.center,
		fovy     = 40,
	}
}

// left_drag: as iso_update, orbit only once a left press is a drag
update_orbit :: proc(c: ^Camera, left_drag: bool, use_mouse := true) {
	if !use_mouse do return
	d := c.position - c.target
	dist := linalg.vector_length(d)
	yaw := math.atan2(d.x, d.z)
	pitch := math.asin(clamp(d.y / dist, -1, 1))

	if window.button_down(.LEFT) && left_drag {
		m := window.mouse_delta()
		yaw -= m.x * 0.005
		pitch = clamp(pitch + m.y * 0.005, -1.5, 1.5)
	}
	dist = max(dist * (1 - window.wheel().y * 0.1), 0.01) // y only: sideways trackpad swipes must not zoom

	c.position = c.target + dist * [3]f32{
		math.cos(pitch) * math.sin(yaw),
		math.sin(pitch),
		math.cos(pitch) * math.cos(yaw),
	}
}
