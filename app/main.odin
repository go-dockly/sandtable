package main

// sandtable: real 3DGS captures through a pixel-art pipeline, Commandos style.
// On WebGPU, with owgpu's device and window and osplat's splat passes (docs/setup.md).
//
//   ./sandtable ../osplat/assets/lizard.spz
//   ./sandtable levels/krakow/level.json
//
// Pass 1 draws the splat cloud into an off-screen target at ss x the art
// resolution (premultiplied RGBA, transparent where nothing was drawn).
// Pass 2 (pixelart/post.odin, from pixlsplat) resolves it to palette-snapped,
// outlined pixel art at the art resolution. The result is scaled up over the
// window (pixelart/upscale.odin).
//
// GLB objects (model.odin, placement.odin) are drawn into the pass 1 target
// before the splats, with the same view & projection, so they are depth tested
// against the cloud and resolved by the same pixel-art pass. They are placed
// and picked with the mouse (editor/): the cursor's ray is unprojected through
// that same view & projection. Tracks and trains likewise (rails.odin, tracks/),
// and the guards and what a mission is about (gameplay.odin, gameplay/).
//
// The terrain proxy (terrain/, terrain_view.odin) is built from the cloud at
// load: the objects stand on it, the cursor finds the ground on it, and its
// grey-box can be drawn in the same place as the objects, instead of or under
// the splats.

import "core:fmt"
import "core:math/linalg"
import "core:os"
import "core:strings"

import "../../osplat/check"
import "../../osplat/cpu"
import "../../owgpu/gpu"
import "../../owgpu/draw"
import "../../owgpu/glb"
import "../../osplat/render"
import "../../owgpu/window"

import "../artgrid"
import "../editor"
import "../pixelart"
import "../scene"
import "../tracks"

BACKGROUND :: [4]u8{16, 14, 20, 255}

frame_views :: proc(free_cam: ^Camera, iso: ^Iso, v: Splat_View) {
	frame_camera(free_cam, v)
	iso_frame(iso, v.center, v.extent)
}

// Share of the extracted palette's samples that come from the GLB object.
MODEL_PALETTE_SHARE :: f32(0.12)

apply_palette :: proc(post: ^pixelart.Post, mode: pixelart.Palette_Mode, v: Splat_View, model_colors: [][4]u8 = nil) {
	cols := v.colors
	mixed := mix_palette_colors(v.colors, model_colors, MODEL_PALETTE_SHARE)
	defer delete(mixed)
	if mixed != nil do cols = mixed
	pal := pixelart.build_palette(mode, cols, BACKGROUND)
	defer delete(pal)
	post.palette = pixelart.palette_of(pal[:], nil, BACKGROUND)
}

// The picture --shot takes: once the keys are pressed (one a frame) and the
// panels have found their size.
SHOT_SETTLE :: 4 // frames

main :: proc() {
	opts, opts_ok := parse_options(os.args[1:])
	if opts.help {
		usage()
		return
	}
	if !opts_ok {
		usage()
		os.exit(2)
	}
	check.verbose, check.print_setup = opts.verbose, opts.verbose
	// a level: its capture, unless one is given, and its scale and terrain cell,
	// so the terrain is built once, as the level was made. A level that exists
	// but cannot be read stops here: nothing may be saved over it.
	if opts.level_arg && !os.exists(opts.level) {
		fmt.eprintf("level %s: no such file\n", opts.level)
		os.exit(1)
	}
	open_at_start := len(opts.level) > 0 && os.exists(opts.level)
	cloud_given := len(opts.cloud) > 0
	if open_at_start {
		l, ok := level_read(opts.level)
		if !ok do os.exit(1)
		if !cloud_given do opts.cloud = scene.resolve(opts.level, l.terrain)
		opts.world_scale = l.world_scale
		opts.cell_m = l.terrain_cell
		opts.max_tilt = l.max_tilt
		scene.destroy(&l)
	}
	cloud_path := strings.clone(opts.cloud if len(opts.cloud) > 0 else "tree.ply")
	defer delete(cloud_path)
	path := cloud_path

	// Esc cancels placing; close the window to quit
	g, window_ok := window.open("sandtable", 1280, 720, {vsync = opts.bench == 0, verbose = opts.verbose, hidden = opts.check || len(opts.shot) > 0})
	if !window_ok do os.exit(1)
	defer window.close()
	d: Draw
	if !draw_init(&d, g) do os.exit(1)
	defer draw_destroy(&d)
	if opts.check do os.exit(0 if run_checks(&d) else 1)

	view, load_err := load_view(g, path)
	if load_err != "" {
		load_err = strings.clone(load_err)
		fmt.eprintf("load %s: %s\n", path, load_err)
		if len(opts.shot) > 0 do os.exit(1)
	}
	defer release_view(&view)

	placement := Placement{overlay = true, visible = true}
	defer placement_destroy(&placement)
	// path of a model that failed to load; a copy, as dropped paths die with
	// the next poll
	model_err_buf: [512]u8
	model_err := ""
	if len(opts.model) > 0 {
		if _, ok := placement_load_asset(&d, &placement, opts.model); !ok {
			model_err = fmt.bprint(model_err_buf[:], opts.model)
		}
	}
	placement_reset(&placement, opts, view)

	ground_proxy := World_Terrain{cell_m = opts.cell_m, export = opts.export}
	defer world_terrain_destroy(&ground_proxy)
	world_terrain_build(&d, &ground_proxy, view, placement.world_scale)
	game_map: World_Map
	defer world_map_destroy(&game_map)

	// pixlsplat's defaults: quant + outline + crisp on, 2x supersampling, no dither
	cfg := pixelart.Settings{quant = true, crisp = true, outline = true, ss = 2, dither = 0}
	tune: Pixel_Tune
	ui: Ui
	ui_init(&ui, &d)
	defer ui_destroy(&ui)
	ps: Panels
	defer panels_destroy(&ps)
	crisp_alpha := f32(0.35)
	palette_mode := pixelart.Palette_Mode.Extracted
	game_cam := true
	grade_strength := f32(1) // Commandos grade; only applied with the Commandos palette

	free_cam: Camera
	iso: Iso
	frame_views(&free_cam, &iso, view)

	lv: Level_State
	defer level_destroy(&lv)
	if !open_at_start { // open_level sets it
		level_set_path(&lv, opts.level if len(opts.level) > 0 else scene.default_level_path(cloud_path, context.temp_allocator))
	}
	missing := 0
	if open_at_start {
		m, ok := open_level(&d, opts.level, &view, &cloud_path, &free_cam, &iso, &placement, &ground_proxy, &lv, keep_cloud = cloud_given)
		if !ok do os.exit(1)
		missing = m
		// --model with a level: the model A places
		if len(opts.model) > 0 {
			if idx, found := placement_load_asset(&d, &placement, opts.model); found && len(placement.ed.instances) == 0 {
				placement.template.asset = idx
			}
		}
	}
	apply_palette(&d.post, palette_mode, view, placement_colors(&placement))

	// the speed test: uncapped, on the gameplay map
	bench := Bench{seconds = opts.bench, out = opts.bench_out}
	defer bench_destroy(&bench)
	if bench.seconds > 0 {
		game_cam = true
		ui.visible = false // the panels are not what is measured
		world_map_build(&d, &game_map, &lv, &placement, ground_proxy)
		bench_start(&bench, &game_map, iso, int(cfg.ss), int(view.count))
		fmt.printfln("bench: %d phases of %.0f s, each after %.0f s of warm-up%s", len(BENCH_PHASES), bench_phase_seconds(&bench), BENCH_WARMUP,
			"" if bench.ok else fmt.tprintf(": cannot start, %s", bench.note))
	}

	frame := 0
	for window.poll() {
		if len(opts.shot) > 0 {
			if frame < len(opts.press) do press(&ui, opts.press[frame])
			if frame == len(opts.press) + SHOT_SETTLE do window.capture(opts.shot)
			if frame > len(opts.press) + SHOT_SETTLE do break
		}
		frame += 1
		if bench.seconds > 0 && bench_frame(&bench, &d, &game_map, &iso, placement.world_scale) do break
		if bench.ok do cfg.ss = type_of(cfg.ss)(bench_ss(&bench))
		ui_begin(&ui)
		ui_mouse := ui_has_mouse(&ui)
		// ---- input ---------------------------------------------------------
		// a level picked in the panels opens like a dropped one
		if len(ps.open_level) > 0 {
			if m, ok := open_level(&d, ps.open_level, &view, &cloud_path, &free_cam, &iso, &placement, &ground_proxy, &lv); ok {
				missing = m
				load_err = ""
				apply_palette(&d.post, palette_mode, view, placement_colors(&placement))
			}
			ps.open_level = ""
		}
		if files := window.dropped(); len(files) > 0 {
			trial_stop(&d, &placement, &iso, &game_cam)
			p := files[0]
			if strings.has_suffix(strings.to_lower(p, context.temp_allocator), ".json") {
				if m, ok := open_level(&d, p, &view, &cloud_path, &free_cam, &iso, &placement, &ground_proxy, &lv); ok {
					missing = m
					load_err = ""
					apply_palette(&d.post, palette_mode, view, placement_colors(&placement))
				}
			} else if glb.is_path(p) && placement.rails.on {
				rails_drop(&d, &lv, &placement, p)
				apply_palette(&d.post, palette_mode, view, placement_colors(&placement))
			} else if glb.is_path(p) {
				// load it (once) and start placing it
				if idx, ok := placement_load_asset(&d, &placement, p); ok {
					template := placement.template
					template.asset = idx
					placement_begin_place(&placement, template)
					model_err = ""
					apply_palette(&d.post, palette_mode, view, placement_colors(&placement))
				} else {
					model_err = fmt.bprint(model_err_buf[:], p)
				}
			} else {
				next, e := load_view(g, p)
				if e == "" {
					release_view(&view)
					view = next
					load_err = ""
					delete(cloud_path)
					cloud_path = strings.clone(p)
					frame_views(&free_cam, &iso, view)
					placement_reset(&placement, opts, view)
					level_new(&lv, cloud_path)
					missing = 0
					world_terrain_build(&d, &ground_proxy, view, placement.world_scale)
					apply_palette(&d.post, palette_mode, view, placement_colors(&placement))
				} else {
					load_err = strings.clone(e) // told until something loads
					fmt.eprintf("load %s: %s\n", p, e)
				}
			}
		}

		// played: every key is the game's (playing.odin), and none of these
		playing := placement.trial.on
		cmd := window.cmd_down()
		if window.pressed(.R) && !cmd && !playing {
			frame_views(&free_cam, &iso, view)
		}
		// ---- level -----------------------------------------------------------
		if !playing {
			if ui_key(&ui, .S, cmd = true) {
				level_save(&lv, &placement, cloud_path, ground_proxy.cell_m, iso)
			}
			if ui_key(&ui, .E, cmd = true) {
				level_export(&d, &lv, &placement, cloud_path, &ground_proxy, &game_map)
			}
			if ui_key(&ui, .R, cmd = true) {
				switch {
				case !os.exists(lv.path):
					level_say(&lv, true, "%s: nothing saved yet", lv.path)
				case level_dirty(&lv, &placement, cloud_path, ground_proxy.cell_m) && !level_confirmed(&lv, .Discard):
					level_say(&lv, true, "unsaved changes: ctrl+R again to drop them and reload %s", lv.path)
				case:
					reload := strings.clone(lv.path, context.temp_allocator)
					if m, ok := open_level(&d, reload, &view, &cloud_path, &free_cam, &iso, &placement, &ground_proxy, &lv); ok {
						missing = m
							apply_palette(&d.post, palette_mode, view, placement_colors(&placement))
					}
				}
			}
			if ui_key(&ui, .C) {
				game_cam = !game_cam
			}
			if ui_key(&ui, .P) {
				palette_mode = .Commandos if palette_mode == .Extracted else .Extracted
				apply_palette(&d.post, palette_mode, view, placement_colors(&placement))
			}
			shift := window.shift_down()
			if (window.pressed(.Z) && shift && !cmd) || ps.rebuild {
				ps.rebuild = false
				world_terrain_build(&d, &ground_proxy, view, placement.world_scale)
				if ground_proxy.view == .Map do world_map_build(&d, &game_map, &lv, &placement, ground_proxy)
			}
			next_view: Maybe(Terrain_View) = ps.want_view
			ps.want_view = nil
			if window.pressed(.TAB) do next_view = Terrain_View((int(ground_proxy.view) + 1) % len(Terrain_View))
			if v, ok := next_view.?; ok && v != ground_proxy.view {
				ground_proxy.view = v
				if ground_proxy.view == .Map do world_map_build(&d, &game_map, &lv, &placement, ground_proxy)
			}
			// toggles, same letters as pixlsplat
			if window.pressed(.Q) do cfg.quant = !cfg.quant
			if window.pressed(.X) do cfg.crisp = !cfg.crisp
			if window.pressed(.E) && !cmd do cfg.outline = !cfg.outline
			if window.pressed(.S) && !cmd do cfg.ss = 3 - cfg.ss // 1 <-> 2
			if window.pressed(.D) do cfg.dither = 0 if cfg.dither >= 1 else cfg.dither + 0.5
			if window.pressed(.G) do grade_strength = 1 if grade_strength <= 0 else grade_strength - 0.5 // 1 -> 0.5 -> 0
		}
		// The extracted palette is built from the ungraded cloud, so the grade only
		// goes with the fixed Commandos palette.
		cfg.grade = grade_strength if palette_mode == .Commandos else 0
		if window.pressed(.LEFT_BRACKET) && !playing do crisp_alpha = clamp(crisp_alpha - 0.05, 0.05, 0.95)
		if window.pressed(.RIGHT_BRACKET) && !playing do crisp_alpha = clamp(crisp_alpha + 0.05, 0.05, 0.95)

		// ---- camera ----------------------------------------------------------
		// a left press only turns the camera once it is a drag, so a click
		// can place or select (editor.Click)
		left_drag := placement.click.dragged
		win := window.size()
		if playing do trial_update(&placement, &iso, window.dt())
		ws := placement.world_scale if placement.world_scale > 0 else 1
		px := level_pixel(&lv, iso, ws)
		camera: Camera
		grid: artgrid.Grid
		if game_cam {
			// the zoom stops at the level's two ends; tuning goes past them
			lo, hi := px.in_.view * ws, px.out.view * ws
			if tune.on do lo, hi = lo / TUNE_REACH, hi * TUNE_REACH
			iso.min_height, iso.max_height = lo, hi
			// the bench drives the camera itself: input would skew its phases
			if !bench.ok do iso_update(&iso, win.y, left_drag, use_mouse = !ui_mouse)
			iso.view_height = clamp(iso.view_height, lo, hi)
			// art rows across the window: between the ends, or held while tuning
			rows := win.y / tune.scale if tune.on else scene.pixel_rows(px, iso.view_height / ws)
			density := rows / iso.view_height // art pixels per world unit
			camera = iso_camera(iso)
			fwd := linalg.normalize(camera.target - camera.position)
			right := linalg.normalize(linalg.cross(fwd, [3]f32{0, 1, 0}))
			up := linalg.cross(right, fwd)
			// rendered from the target on the art grid, over the whole target
			grid = artgrid.game(win, density, iso.view_height, camera.target, right, up)
			shift := grid.snapped - camera.target
			camera.target += shift
			camera.position += shift
			camera.fovy = f32(grid.h) / density
			if !bench.ok && !cmd && !playing do pixel_keys(&ui, &lv, &tune, iso, ws, win.y, grid.scale)
		} else {
			update_orbit(&free_cam, left_drag, use_mouse = !ui_mouse)
			camera = free_cam
			grid = artgrid.fixed({i32(win.x), i32(win.y)}, PIXEL_SIZE_FREE, camera.target)
		}
		bench.art = {grid.w, grid.h}
		near, far := cpu.clip_planes(view.extent, game_cam, iso.distance)

		// the scene pass's view & projection, also for the cursor's ray
		rw, rh := f32(grid.w * cfg.ss), f32(grid.h * cfg.ss)
		aspect := rw / rh
		view_m := camera_view(camera)
		proj_m := camera_projection(camera, aspect, near, far)
		view_proj := proj_m * view_m

		// ---- objects: keyboard, then mouse, then onto the terrain --------------
		if !playing {
			if ui_key(&ui, .ONE) do tool_toggle(&placement, &lv, .Tracks)
			if ui_key(&ui, .TWO) do tool_toggle(&placement, &lv, .Gameplay)
			switch tool(&placement) {
			case .Tracks:   rails_keys(&ui, &lv, &placement)
			case .Gameplay: play_keys(&ui, &lv, &placement)
			case .Objects:  placement_keys(&placement, camera, max(view.extent, 1e-4) if view.count > 0 else 1, window.dt(), ground_proxy.ok)
			}
		}
		mouse := window.mouse()
		// the picture is drawn at grid.origin, grid.size (it overhangs the window)
		lo, hi := linalg.max(grid.origin, 0), linalg.min(grid.origin + grid.size, win)
		on_picture := mouse.x >= lo.x && mouse.y >= lo.y && mouse.x < hi.x && mouse.y < hi.y
		ray, ray_ok := editor.screen_ray(linalg.inverse(view_proj), editor.ndc_from_screen(mouse - grid.origin, grid.size.x, grid.size.y))
		overlay := Overlay{&d.canvas, view_proj, grid.origin, grid.size}
		rails_update(&d, &placement, &ground_proxy)
		on_scene := ray_ok && on_picture && !ui_mouse
		if playing { // the mouse is the camera's
			editor.click_update(&placement.click, window.button_down(.LEFT), mouse)
			rails_update(&d, &placement, &ground_proxy)
		} else {
			if tool(&placement) == .Gameplay do play_update(&d, &placement, ground_proxy, &game_map, &lv)
			switch tool(&placement) {
			case .Tracks:   rails_mouse(&placement, overlay, ray, on_scene, mouse, ground_proxy.t, ground_proxy.ok)
			case .Gameplay: play_mouse(&placement, overlay, ray, on_scene, mouse, ground_proxy, &game_map)
			case .Objects:  placement_mouse(&placement, ray, on_scene, mouse, ground_proxy.t, ground_proxy.ok)
			}
			rails_update(&d, &placement, &ground_proxy)
			if tool(&placement) == .Tracks do rails_check(&d, &placement, ground_proxy, &game_map, &lv)
			if tool(&placement) == .Gameplay {
				play_update(&d, &placement, ground_proxy, &game_map, &lv)
				play_run(&placement, &game_map, window.dt())
			}
		}
		switch {
		case playing:
			if window.pressed(.ESCAPE) || window.pressed(.THREE) do trial_stop(&d, &placement, &iso, &game_cam)
		case ui_key(&ui, .THREE) && bench.seconds == 0:
			here: Maybe([2]f32)
			if window.shift_down() {
				here = trial_here(ray, on_scene, &placement, ground_proxy)
				if here == nil do level_say(&lv, true, "shift+3 begins where the mouse is: point at the ground")
			}
			if here != nil || !window.shift_down() do trial_start(&d, &lv, &placement, cloud_path, &ground_proxy, &game_map, &iso, &game_cam, here)
		}
		playing = placement.trial.on
		placement_settle(&placement, ground_proxy.t, ground_proxy.ok)
		if lv.baseline { // just opened: what "saved" looks like, once settled
			delete(lv.saved)
			lv.saved = strings.clone(level_text(&lv, &placement, cloud_path, ground_proxy.cell_m, nil))
			lv.baseline = false
		}
		dirty := level_dirty(&lv, &placement, cloud_path, ground_proxy.cell_m)

		show_model := placement.visible && placement_has_objects(&placement)
		show_box := ground_proxy.ok && (ground_proxy.view == .Greybox || ground_proxy.view == .Both)
		show_map := ground_proxy.view == .Map && game_map.ok
		show_splats := view.count > 0 && (ground_proxy.view == .Splats || ground_proxy.view == .Both)
		if show_map do world_map_guard(&game_map, placement.cursor, placement.cursor_ok && tool(&placement) == .Objects, camera.target - camera.position)

		// ---- outlines and panels, onto the canvas ----------------------------
		draw.canvas_begin(&d.canvas, win, window.scale())
		if playing {
			trial_overlay(overlay, &placement, &game_map)
		} else {
			draw_placement_overlay(overlay, &placement, ground_proxy.t, ground_proxy.ok)
			rails_overlay(overlay, &placement)
			play_overlay(overlay, &placement, ground_proxy, &game_map)
			panels(&ui, &ps, Ui_Env{
				lv = &lv, p = &placement, wt = &ground_proxy, wm = &game_map,
				cfg = &cfg, crisp_alpha = &crisp_alpha, grade = &grade_strength, tune = &tune,
				palette = palette_mode, game_cam = game_cam, px = px, grid = grid,
				view_height = iso.view_height, world_scale = ws, win = win, splats = int(view.count),
				title = view.name if len(view.name) > 0 else path,
				load_err = fmt.tprintf("load failed: %s", load_err) if load_err != "" else "",
				model_err = model_err, dirty = dirty, missing = missing,
				cursor_game = level_cursor_game(&lv, &placement, ground_proxy),
			})
		}
		ui_end(&ui)
		if ps.take_over && !playing do play_import(&lv, &placement, ground_proxy, &game_map)
		rails_update(&d, &placement, &ground_proxy) // what a click or the panel changed
		tracks.run(&placement.rails.ed, window.dt())
		draw_message(&ui, &lv, win)

		// ---- the frame -------------------------------------------------------
		// a panel's click may have changed ss since the camera was set up:
		// that is for the next frame
		settings := cfg
		settings.ss = i32(rh) / grid.h
		if f, ok := window.frame_begin(); ok {
			timing := bench.ok
			render.timer_begin_frame(&d.timer)
			d.timer.tag = bench_tag(&bench)
			// before the splats are seen to: a sort starts their count again
			first := bench_first(&bench, &d, &view)
			if show_splats {
				fwd := linalg.normalize(camera.target - camera.position)
				work := splats_encode(&d, &view, f.enc, {
					cam = {view = view_m, proj = proj_m, screen = {rw, rh}, near = near, far = far, ortho = game_cam, margin = cpu.CULL_MARGIN if game_cam else 0},
					valid = true, fwd = fwd, target = camera.target, half = {camera.fovy * 0.5 * aspect, camera.fovy * 0.5},
				})
				bench_sorted(&bench, work)
			}

			// pass 1: opaque objects first: they write depth, the splats test
			// against them
			pass := scene_begin(&d, f.enc, grid.w, grid.h, settings.ss)
			if show_model do placement_draw(&d, &placement, view_proj)
			rails_draw(&d, &placement, view_proj)
			if playing do trial_draw(&d, &placement, view_proj)
			else do play_draw(&d, &placement, ground_proxy, &game_map)
			if show_box do greybox_draw(&d, ground_proxy.box, view_proj)
			if show_map do world_map_draw(&d, &game_map, view_proj)
			if bench.ok do bench_draw(&d, &bench, &game_map)
			draw.solid_draw(g, &d.solid, pass, view_proj)
			if show_splats do splats_draw(&d, &view, pass, settings.crisp, crisp_alpha, first)
			scene_end(pass)

			// pass 2: resolved to pixel art, then over the window
			pixelart.post_encode(g, &d.post, f.enc, d.scene.color_view, d.art.color_view, grid.w, grid.h, settings)
			pixelart.upscale_encode(g, &d.upscale, f.enc, d.art.color_view, f.view, grid.origin * window.scale(), grid.scale * window.scale())
			draw.canvas_draw(&d.canvas, f.enc, f.view, f.w, f.h)
			if timing do render.timer_encode(&d.timer, f.enc, nil)
			if !window.frame_end(f) do os.exit(1)
			if timing do render.timer_after_submit(&d.timer)
		}
		free_all(context.temp_allocator)
	}

	if bench.seconds > 0 do bench_report(&bench, &game_map)

	trial_stop(&d, &placement, &iso, &game_cam) // the view is the editor's again
	// closing with unsaved changes: keep them next to the level
	if len(opts.shot) == 0 do level_autosave(&lv, &placement, cloud_path, ground_proxy.cell_m, iso)
	if gpu.errors > 0 {
		fmt.eprintfln("%d wgpu errors (the first are printed above)", gpu.errors)
		if len(opts.shot) > 0 do os.exit(1)
	}
}

// A key of --press.
press :: proc(ui: ^Ui, p: Ui_Press) {
	if p.cmd do ui_press(ui, p.key, cmd = true)
	else do window.tap(p.key)
}

