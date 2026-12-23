package main

// The editor's UI: microui panels (panels.odin) drawn on owgpu's canvas
// (draw/canvas.odin) in JetBrains Mono: the window's input into microui,
// microui's commands out to the canvas. Text is the canvas's, not microui's
// built-in atlas font; the atlas is still used for microui's icons (close,
// check, expand).
//
//   F1   hide / show the UI (screenshots, the bench)
//
// While the mouse is over a panel, or a slider is being dragged, the scene
// leaves the mouse alone (ui_has_mouse): no placing, picking, panning or
// zooming through a panel.
//
// Buttons press the same shortcuts as the keys (ui_press, ui_key), so an
// action has one code path whichever way it was asked for.

import "core:math"
import "core:unicode/utf8"

import mu "vendor:microui"

import "../../owgpu/draw"
import "../../owgpu/window"

UI_TEXT :: 15 // text size, points

Ui_Press :: struct {
	key: window.Key,
	cmd: bool,
}

Ui :: struct {
	ctx:     ^mu.Context,
	canvas:  ^draw.Canvas,
	atlas:   u64, // microui's icons, the canvas's texture
	visible: bool,
	mouse:   bool,         // the mouse is on a panel (set at the end of the last frame)
	scene_drag: bool,      // a button went down off the panels and is still down: the scene keeps it
	now:     [8]Ui_Press,  // pressed by a button last frame, read this frame
	n_now:   int,
	next:    [8]Ui_Press,  // pressed this frame
	n_next:  int,
}

ui_init :: proc(ui: ^Ui, d: ^Draw) {
	ui.ctx = new(mu.Context)
	mu.init(ui.ctx, ui_set_clipboard, ui_get_clipboard)
	ui.canvas = &d.canvas

	// the icons from microui's atlas, as white with alpha
	pixels := make([]u8, 4 * mu.DEFAULT_ATLAS_WIDTH * mu.DEFAULT_ATLAS_HEIGHT)
	defer delete(pixels)
	for alpha, i in mu.default_atlas_alpha {
		pixels[4 * i], pixels[4 * i + 1], pixels[4 * i + 2], pixels[4 * i + 3] = 255, 255, 255, alpha
	}
	ui.atlas = draw.mesh_texture(d.g, &d.canvas.mesh, mu.DEFAULT_ATLAS_WIDTH, mu.DEFAULT_ATLAS_HEIGHT, pixels)

	ui.ctx.text_width = ui_text_width
	ui.ctx.text_height = ui_text_height
	ui.ctx.style.font = mu.Font(ui.canvas)
	ui_style(ui.ctx.style)
	ui.visible = true
}

ui_destroy :: proc(ui: ^Ui) {
	free(ui.ctx) // the texture goes with the canvas
	ui^ = {}
}

// Dark, a little see-through, so the level shows behind.
ui_style :: proc(s: ^mu.Style) {
	s.size = {64, UI_TEXT + 6}
	s.padding = 6
	s.spacing = 4
	s.indent = 14
	s.title_height = UI_TEXT + 10
	s.footer_height = 0
	s.scrollbar_size = 10
	s.thumb_size = 8
	c := &s.colors
	c[.TEXT]         = {222, 224, 228, 255}
	c[.SELECTION_BG] = {90, 110, 150, 255}
	c[.BORDER]       = {18, 19, 22, 255}
	c[.WINDOW_BG]    = {26, 27, 32, 225}
	c[.TITLE_BG]     = {38, 41, 50, 245}
	c[.TITLE_TEXT]   = {240, 241, 244, 255}
	c[.PANEL_BG]     = {0, 0, 0, 0}
	c[.BUTTON]       = {52, 56, 68, 255}
	c[.BUTTON_HOVER] = {70, 76, 94, 255}
	c[.BUTTON_FOCUS] = {92, 100, 124, 255}
	c[.BASE]         = {36, 38, 46, 255}
	c[.BASE_HOVER]   = {44, 47, 57, 255}
	c[.BASE_FOCUS]   = {50, 54, 66, 255}
	c[.SCROLL_BASE]  = {36, 38, 46, 255}
	c[.SCROLL_THUMB] = {72, 76, 92, 255}
}

ui_text_width :: proc(font: mu.Font, str: string) -> i32 {
	canvas := (^draw.Canvas)(rawptr(font))
	if canvas == nil do return 0
	return i32(math.ceil(draw.canvas_measure(canvas, str, UI_TEXT)))
}

ui_text_height :: proc(font: mu.Font) -> i32 {
	return UI_TEXT
}

// Frame start: the presses buttons made last frame become this frame's, the
// input goes to microui, and microui starts collecting the panels.
ui_begin :: proc(ui: ^Ui) {
	ui.now, ui.n_now = ui.next, ui.n_next
	ui.n_next = 0
	if window.pressed(.F1) do ui.visible = !ui.visible
	pressed := window.button_pressed(.LEFT) || window.button_pressed(.RIGHT) || window.button_pressed(.MIDDLE)
	down := window.button_down(.LEFT) || window.button_down(.RIGHT) || window.button_down(.MIDDLE)
	if pressed do ui.scene_drag = !ui.mouse
	if !down do ui.scene_drag = false
	ui_forward_input(ui)
	mu.begin(ui.ctx)
}

// Frame end: what the panels made, onto the canvas, and whether the UI has the
// mouse for next frame.
ui_end :: proc(ui: ^Ui) {
	mu.end(ui.ctx)
	ctx, canvas := ui.ctx, ui.canvas
	ui.mouse = ui.visible && (ctx.hover_root != nil || (ctx.focus_id != 0 && ctx.mouse_down_bits != {}))

	colour :: proc(c: mu.Color) -> [4]u8 {return {c.r, c.g, c.b, c.a}}
	cmd: ^mu.Command
	for variant in mu.next_command_iterator(ctx, &cmd) {
		switch c in variant {
		case ^mu.Command_Text:
			draw.canvas_text(canvas, c.str, f32(c.pos.x), f32(c.pos.y), UI_TEXT, colour(c.color))
		case ^mu.Command_Rect:
			draw.canvas_rect(canvas, f32(c.rect.x), f32(c.rect.y), f32(c.rect.w), f32(c.rect.h), colour(c.color))
		case ^mu.Command_Icon:
			r := mu.default_atlas[c.id]
			x := c.rect.x + (c.rect.w - r.w) / 2
			y := c.rect.y + (c.rect.h - r.h) / 2
			part := [4]f32{f32(r.x), f32(r.y), f32(r.x + r.w), f32(r.y + r.h)}
			part /= {mu.DEFAULT_ATLAS_WIDTH, mu.DEFAULT_ATLAS_HEIGHT, mu.DEFAULT_ATLAS_WIDTH, mu.DEFAULT_ATLAS_HEIGHT}
			draw.canvas_image(canvas, ui.atlas, part, f32(x), f32(y), f32(r.w), f32(r.h), colour(c.color))
		case ^mu.Command_Clip:
			draw.canvas_clip(canvas, f32(c.rect.x), f32(c.rect.y), f32(c.rect.w), f32(c.rect.h))
		case ^mu.Command_Jump:
		}
	}
	draw.canvas_unclip(canvas)
}

// The scene may use the mouse.
ui_has_mouse :: proc(ui: ^Ui) -> bool {
	return ui.mouse && !ui.scene_drag
}

// A button pressing a shortcut, for next frame.
ui_press :: proc(ui: ^Ui, key: window.Key, cmd := false) {
	if ui.n_next < len(ui.next) {
		ui.next[ui.n_next] = {key, cmd}
		ui.n_next += 1
	}
}

// The shortcut was pressed, on the keyboard (with ctrl / cmd held or not, as
// `cmd` says) or by a button.
ui_key :: proc(ui: ^Ui, key: window.Key, cmd := false) -> bool {
	if window.pressed(key) && window.cmd_down() == cmd do return true
	for p in ui.now[:ui.n_now] do if p.key == key && p.cmd == cmd do return true
	return false
}

// Text drawn outside the panels (the message line).
ui_text :: proc(ui: ^Ui, text: string, x, y: f32, color: [4]u8) {
	draw.canvas_text(ui.canvas, text, x, y, UI_TEXT, color)
}

ui_measure :: proc(ui: ^Ui, text: string) -> f32 {
	return draw.canvas_measure(ui.canvas, text, UI_TEXT)
}

@(private = "file")
ui_forward_input :: proc(ui: ^Ui) {
	ctx := ui.ctx
	// typed text (no text fields yet, but microui wants it)
	buf: [128]u8
	n := 0
	for r in window.typed() {
		if n >= len(buf) - 4 do break
		b, k := utf8.encode_rune(r)
		copy(buf[n:], b[:k])
		n += k
	}
	mu.input_text(ctx, string(buf[:n]))

	pos := window.mouse()
	x, y := i32(pos.x), i32(pos.y)
	mu.input_mouse_move(ctx, x, y)
	wheel := window.wheel()
	mu.input_scroll(ctx, i32(wheel.x * -30), i32(wheel.y * -30))
	Button :: struct {
		on: window.Button,
		mu: mu.Mouse,
	}
	for b in ([?]Button{{.LEFT, .LEFT}, {.RIGHT, .RIGHT}, {.MIDDLE, .MIDDLE}}) {
		if window.button_pressed(b.on) do mu.input_mouse_down(ctx, x, y, b.mu)
		if window.button_released(b.on) do mu.input_mouse_up(ctx, x, y, b.mu)
	}
	Key :: struct {
		on: window.Key,
		mu: mu.Key,
	}
	for k in ([?]Key{
		{.LEFT_SHIFT, .SHIFT}, {.RIGHT_SHIFT, .SHIFT}, {.LEFT_CONTROL, .CTRL}, {.RIGHT_CONTROL, .CTRL},
		{.LEFT_ALT, .ALT}, {.RIGHT_ALT, .ALT}, {.ENTER, .RETURN}, {.BACKSPACE, .BACKSPACE},
	}) {
		if window.pressed(k.on) do mu.input_key_down(ctx, k.mu)
		if window.released(k.on) do mu.input_key_up(ctx, k.mu)
	}
}

@(private = "file")
ui_set_clipboard :: proc(user_data: rawptr, text: string) -> bool {
	window.set_clipboard(text)
	return true
}

@(private = "file")
ui_get_clipboard :: proc(user_data: rawptr) -> (string, bool) {
	text := window.clipboard()
	return text, len(text) > 0
}
