package main

// Tracks and trains on the window's side: mouse, keys, models, drawing. What
// they are and how they are edited is tracks/ (no window, `odin test tracks`);
// how they curve, stand and run is commandos' rail/, and how they look its
// raildraw/, so this is what the game shows.
//
//   1              edit tracks / back to the objects. While it is on, the
//                  mouse and these keys are the tracks':
//   A              draw a track, a click a point; on from a selected end.
//                  A click on the first point closes a ring
//   Enter, Esc     done; Esc then deselects
//   click          select a point, stop, train or track
//   W              move the selected point, train or stop
//   I              a point more, where the cursor is along the track
//   T              put a train on the track under the cursor
//   H              put a stop for the selected train
//   Delete / Bksp  delete what is selected
//   Space          the trains run, as in the game / back to their start
//   ctrl+Z, +shift undo, redo: of the tracks only
//   drop a .glb    a vehicle: a car more for the selected train
//
// The rest (speed, cars, how long a stop lasts, rings, which way a track is
// run) is in the panel.

import "core:fmt"
import "core:math"
import "core:math/linalg"
import "core:strings"

import "../../owgpu/draw"
import "../../owgpu/window"
import "cmd:rail"
import "cmd:raildraw"

import "../editor"
import "../scene"
import "../terrain"
import "../tracks"

Rails :: struct {
	ed:      tracks.Editor,
	on:      bool, // the mouse and keys are the tracks'
	models:  [dynamic]^Rail_Model, // by path, for as long as the program runs: undo brings them back
	mesh:    draw.Solid_Mesh, // the rails, in metres
	machines: map[^rail.Vehicle]raildraw.Machine,
	built:   Rails_Key,
	has_mesh: bool,
	obstacles: [dynamic]tracks.Obstacle, // while tracks are edited: what is in their way
	checked:  Obstacles_Key,
	speed, wait: f32, // the panel's sliders
}

// What the curves were made for: when it changes they are made again.
Rails_Key :: struct {
	version, terrain: int,
	world_scale:      f32,
	plane_y:          f32,
}

// What the obstacles were looked for with.
Obstacles_Key :: struct {
	rails: Rails_Key,
	maps:  int,
}

Rail_Model :: struct {
	path:    string,
	err:     string, // why it is no vehicle; "" it is one
	vehicle: rail.Vehicle,
	colours: [][4]u8,
}

rails_destroy :: proc(r: ^Rails) {
	tracks.destroy_editor(&r.ed)
	tracks.obstacles_destroy(&r.obstacles)
	if r.has_mesh do draw.solid_mesh_free(&r.mesh)
	for _, &m in r.machines do raildraw.machine_destroy(&m)
	delete(r.machines)
	for m in r.models {
		if m.err == "" do rail.vehicle_destroy(&m.vehicle)
		delete(m.path)
		delete(m.err)
		delete(m.colours)
		free(m)
	}
	delete(r.models)
	r^ = {}
}

// The model of a path, loaded the first time it is asked for.
rail_model :: proc(d: ^Draw, r: ^Rails, path: string) -> ^Rail_Model {
	for m in r.models do if m.path == path do return m
	m := new(Rail_Model)
	m.path = strings.clone(path)
	v, err := rail.vehicle_load(path)
	if err == "" {
		m.vehicle = v
		m.colours = model_colors(v.model)
		r.machines[&m.vehicle] = raildraw.machine_make(d.g, &d.solid, v.model)
	} else {
		m.err = strings.clone(err)
		fmt.eprintfln("vehicle %s: %s", path, err)
	}
	append(&r.models, m)
	return m
}

// Loads what the railway names. How many are missing.
rails_load :: proc(d: ^Draw, r: ^Rails) -> (missing: int) {
	clear(&r.ed.vehicles)
	for v in r.ed.way.vehicles {
		m := rail_model(d, r, v.path)
		if m.err == "" do r.ed.vehicles[v.id] = &m.vehicle
		else do missing += 1
	}
	return
}

// The curves, the rails' mesh and the trains, if anything they come from
// changed. Before they are asked for anything: once a frame, and on an export.
rails_update :: proc(d: ^Draw, p: ^Placement, wt: ^World_Terrain) {
	r := &p.rails
	key := Rails_Key{r.ed.version, wt.builds, p.world_scale, p.start.ground}
	if key == r.built do return
	r.built = key
	rails_load(d, r)
	tracks.rebuild(&r.ed, {wt.t, wt.ok, p.start.ground, p.world_scale})
	if r.has_mesh do draw.solid_mesh_free(&r.mesh)
	r.has_mesh = false
	shapes: draw.Shapes
	defer draw.shapes_destroy(&shapes)
	for &l in r.ed.lines do if l.length > 0 do raildraw.track_shapes(&shapes, &l)
	if len(shapes.opaque) == 0 do return
	r.mesh, r.has_mesh = draw.solid_mesh(d.g, shapes.opaque[:]), true
}

// What stands in the tracks' way, looked for again if they or the map changed.
// After rails_update.
rails_check :: proc(d: ^Draw, p: ^Placement, wt: World_Terrain, wm: ^World_Map, lv: ^Level_State) {
	r := &p.rails
	if len(r.ed.way.tracks) > 0 do world_map_fresh(d, wm, lv, p, wt)
	key := Obstacles_Key{r.built, wm.builds}
	if key == r.checked do return
	r.checked = key
	tracks.obstacles_destroy(&r.obstacles)
	if wm.ok do r.obstacles = tracks.obstacles(&r.ed, &wm.m, p.world_scale)
}

// Everything on rails, into the scene pass. It is in metres.
rails_draw :: proc(d: ^Draw, p: ^Placement, view_proj: Mat4) {
	r := &p.rails
	if !p.visible do return
	m := view_proj * linalg.matrix4_scale([3]f32{p.world_scale, p.world_scale, p.world_scale})
	if r.has_mesh do draw.solid_add(&d.solid, r.mesh, m, 1, .Two_Sided)
	if p.trial.on do return // the game's trains run (playing.odin)
	for &t in r.ed.runs do if t.train.track != nil do raildraw.train_add(&d.solid, &t.train, r.machines, m, SUN)
}

// ---------------------------------------------------------------------------
// Input
// ---------------------------------------------------------------------------

rails_toggle :: proc(p: ^Placement) {
	r := &p.rails
	r.on = !r.on
	p.hover = 0
	if r.on {
		if p.ed.mode != .Select do editor.cancel(&p.ed)
		editor.select(&p.ed, 0)
	} else {
		if r.ed.mode != .Select do tracks.cancel(&r.ed)
		r.ed.hover, r.ed.running = {}, false
	}
}

rails_keys :: proc(ui: ^Ui, lv: ^Level_State, p: ^Placement) {
	e := &p.rails.ed
	ws := p.world_scale
	if !window.button_down(.LEFT) do tracks.release(e)
	if window.cmd_down() {
		if window.pressed(.Z) {
			if window.shift_down() do tracks.redo(e)
			else do tracks.undo(e)
		}
		if window.pressed(.Y) do tracks.redo(e)
		return
	}
	if ui_key(ui, .A) do tracks.begin_draw(e)
	if ui_key(ui, .W) do tracks.begin_move(e)
	if ui_key(ui, .T) && !tracks.begin_train(e) {
		level_say(lv, true, "a train needs a track (A) first" if len(e.way.tracks) == 0 else "a train needs a model: drop a locomotive's or a wagon's .glb")
	}
	if ui_key(ui, .H) && !tracks.begin_stop(e) do level_say(lv, true, "whose stop? Select a train first")
	if window.pressed(.I) && p.cursor_ok do tracks.insert(e, p.cursor.xz, ws)
	if ui_key(ui, .DELETE) || window.pressed(.BACKSPACE) do tracks.erase(e, ws)
	if window.pressed(.ESCAPE) || window.pressed(.ENTER) && e.mode == .Draw do tracks.cancel(e)
	if ui_key(ui, .SPACE) {
		if e.mode != .Select do tracks.cancel(e)
		e.running = !e.running
		if !e.running do e.version += 1 // back to their start
	}
}

// The mouse, once a frame, after the curves are made. ray_ok: as for the
// objects (placement_mouse).
rails_mouse :: proc(p: ^Placement, o: Overlay, ray: editor.Ray, ray_ok: bool, mouse: [2]f32, ter: terrain.Terrain, has_terrain: bool) {
	e := &p.rails.ed
	clicked := editor.click_update(&p.click, window.button_down(.LEFT), mouse)
	p.cursor_ok, e.hover, e.ghost.ok = false, {}, false
	if !ray_ok do return
	// on the ground, also behind a house: a track lies on it, and a point
	// belongs under the mouse, not at the foot of the wall it is over
	p.cursor, p.cursor_ok = cursor_ground(ray, ter, has_terrain, p.start.ground)
	if e.mode == .Select || e.mode == .Draw do e.hover = rails_pick(p, o, ray, mouse)
	if !p.cursor_ok do return
	tracks.follow(e, p.cursor.xz, p.world_scale)
	if clicked do tracks.click(e, p.cursor.xz, e.hover, p.world_scale)
}

// Where a ray meets the bare ground, whatever stands on it; off the capture
// the plane at plane_y.
cursor_ground :: proc(ray: editor.Ray, ter: terrain.Terrain, has_terrain: bool, plane_y: f32) -> (p: [3]f32, ok: bool) {
	if has_terrain {
		if hit, _, on := terrain.raycast(ter, ray.origin, ray.dir, .Ground); on do return hit, true
	}
	hit, _, on := editor.ray_plane_y(ray, plane_y)
	return hit, on
}

RAILS_REACH :: f32(10) // points on screen: how near the mouse has to be

// What is under the mouse: a stop or a point first, they are small; then a
// train; then a track.
rails_pick :: proc(p: ^Placement, o: Overlay, ray: editor.Ray, mouse: [2]f32) -> (hit: tracks.Pick) {
	e := &p.rails.ed
	best := RAILS_REACH
	try :: proc(o: Overlay, at: [3]f32, mouse: [2]f32, best: ^f32, hit: ^tracks.Pick, what: tracks.Pick) {
		q, ok := project_point(o, at)
		if d := linalg.length(q - mouse); ok && d < best^ do best^, hit^ = d, what
	}
	for t, i in e.way.tracks do for q, n in t.points do try(o, rails_place(p, i, q), mouse, &best, &hit, {.Point, i, n})
	if e.mode == .Draw do return
	for t, i in e.way.trains {
		k := tracks.track_index(e.way, t.track)
		if k < 0 do continue
		for s, n in t.stops {
			at := rails_place(p, k, s.at)
			try(o, at, mouse, &best, &hit, {.Stop, i, n})
			try(o, at + {0, STOP_POST * p.world_scale, 0}, mouse, &best, &hit, {.Stop, i, n})
		}
		// one that does not stand there is known by its front's place
		if e.runs[i].train.track == nil do try(o, rails_place(p, k, t.at), mouse, &best, &hit, {.Train, i, 0})
	}
	if hit.kind != .None do return

	near := max(f32)
	r := editor.Ray{ray.origin / p.world_scale, ray.dir}
	for &run, i in e.runs do if run.train.track != nil do for c, k in run.train.cars {
		if t, ok := editor.ray_box(r, rail.car_place(&run.train, k), c.vehicle.lo, c.vehicle.hi); ok && t < near do near, hit = t, {.Train, i, 0}
	}
	if hit.kind != .None do return

	for l, i in e.lines {
		was: [2]f32
		seen := false
		for q in l.points {
			s, ok := project_point(o, rails_world(p, q))
			if ok && seen {
				way := s - was
				u := clamp(linalg.dot(mouse - was, way) / max(linalg.dot(way, way), 1e-6), 0, 1)
				if d := linalg.length(was + way * u - mouse); d < best do best, hit = d, {.Track, i, 0}
			}
			was, seen = s, ok
		}
	}
	return
}

// A point of a curve (metres, height last) in the world.
rails_world :: proc(p: ^Placement, q: [3]f32) -> [3]f32 {
	return q.xzy * p.world_scale
}

// A place on or by a track in the world, as high as the rails there.
rails_place :: proc(p: ^Placement, track: int, xz: [2]f32) -> [3]f32 {
	l := &p.rails.ed.lines[track]
	h := p.start.ground
	if len(l.points) > 1 {
		at, _ := rail.track_nearest(l, xz / p.world_scale)
		h = rail.track_at(l, at).z * p.world_scale
	} else if p.cursor_ok {
		h = p.cursor.y // the first point, just clicked
	}
	return {xz.x, h, xz.y}
}

// A .glb dropped while tracks are edited.
rails_drop :: proc(d: ^Draw, lv: ^Level_State, p: ^Placement, path: string) {
	r := &p.rails
	m := rail_model(d, r, path)
	if m.err != "" {
		level_say(lv, true, "%s does not run on rails: %s", short_path(path), m.err)
		return
	}
	taken := make([]string, len(r.ed.way.vehicles), context.temp_allocator)
	for v, i in r.ed.way.vehicles do taken[i] = v.id
	id := tracks.add_vehicle(&r.ed, scene.asset_id(path, taken, context.temp_allocator), path)
	r.ed.vehicles[id] = &m.vehicle
	if t := tracks.picked_train(&r.ed); t >= 0 {
		tracks.add_car(&r.ed, t, id, p.world_scale)
		level_say(lv, false, "%s: a car more for %s", id, r.ed.way.trains[t].id)
	} else {
		level_say(lv, false, "%s is ready: T puts a train on a track", id)
	}
}

// The railway as the level (or the mission) at `file` writes it: its models'
// paths relative to that. Temp allocator.
rails_relative :: proc(way: tracks.Railway, file: string) -> tracks.Railway {
	out := tracks.clone(way, context.temp_allocator)
	for &v in out.vehicles do v.path = scene.relative(file, v.path, context.temp_allocator)
	return out
}

// For the export: without the trains the game would refuse, which would keep
// the whole mission from loading. They are named in `left_out`.
rails_export :: proc(p: ^Placement, mission_path: string) -> (way: tracks.Railway, left_out: []string) {
	e := &p.rails.ed
	way = rails_relative(e.way, mission_path)
	out := make([dynamic]string, context.temp_allocator)
	good := make([dynamic]tracks.Train, context.temp_allocator)
	used := make(map[string]bool, allocator = context.temp_allocator)
	for t, i in way.trains {
		if why := tracks.problem(e, i, p.world_scale); why != "" {
			append(&out, fmt.tprintf("%s left out: %s", t.id, why))
			continue
		}
		append(&good, t)
		for c in t.cars do used[c.vehicle] = true
	}
	way.trains = good
	// a model that does not load stops the game too, and one nobody uses is only slow
	vehicles := make([dynamic]tracks.Vehicle, context.temp_allocator)
	for v in way.vehicles do if v.id in used do append(&vehicles, v)
	way.vehicles = vehicles
	return way, out[:]
}

// ---------------------------------------------------------------------------
// What is drawn over the picture while tracks are edited
// ---------------------------------------------------------------------------

STOP_POST :: f32(4) // metres

RAILS_LINE  :: [4]u8{110, 230, 255, 160}
RAILS_POINT :: [4]u8{110, 230, 255, 255}
RAILS_STOP  :: [4]u8{255, 120, 100, 255}
RAILS_TRAIN :: [4]u8{120, 255, 140, 255}
OBSTACLE_THROUGH :: [4]u8{255, 70, 60, 255}
OBSTACLE_NEAR    :: [4]u8{255, 175, 60, 255}

rails_overlay :: proc(o: Overlay, p: ^Placement) {
	r := &p.rails
	e := &r.ed
	if !r.on || !p.visible do return
	ws := p.world_scale
	colour :: proc(e: ^tracks.Editor, what: tracks.Pick, plain: [4]u8) -> [4]u8 {
		if e.picked == what do return OVERLAY_PREVIEW if e.mode == .Move else OVERLAY_SELECTED
		if e.hover == what do return OVERLAY_HOVER
		return plain
	}
	spot :: proc(o: Overlay, at: [3]f32, half: f32, col: [4]u8) {
		if q, ok := project_point(o, at); ok {
			draw.canvas_rect(o.canvas, q.x - half - 1, q.y - half - 1, 2 * half + 2, 2 * half + 2, {20, 21, 25, 255})
			draw.canvas_rect(o.canvas, q.x - half, q.y - half, 2 * half, 2 * half, col)
		}
	}
	label :: proc(o: Overlay, at: [3]f32, text: string, col: [4]u8) {
		if q, ok := project_point(o, at); ok do draw.canvas_text(o.canvas, text, q.x + 8, q.y - 8, UI_TEXT, col)
	}

	names := make([dynamic][3]f32, context.temp_allocator) // x, y, width
	for &l, i in e.lines {
		this := e.picked.kind == .Track && e.picked.i == i
		col := colour(e, {.Track, i, 0}, RAILS_LINE)
		for k := 0; k + 1 < len(l.points); k += 2 { // a metre a piece
			overlay_line(o, rails_world(p, l.points[k]), rails_world(p, l.points[min(k + 2, len(l.points) - 1)]), col, 2 if this else 1)
		}
		// which way it is run
		ARROWS :: f32(25)
		for n in 0 ..< int(l.length / ARROWS) + 1 {
			at := min((f32(n) + 0.5) * ARROWS, l.length / 2 if n == 0 else l.length - 1)
			tip, tail := rail.track_at(&l, at + 0.8), rail.track_at(&l, at - 0.8)
			d := tip - tail
			for side in ([2]f32{-1, 1}) do overlay_line(o, rails_world(p, tail + {-d.y, d.x, 0} * side * 0.6), rails_world(p, tip), col, 2)
		}
		for ob in r.obstacles do if ob.track == i {
			red := OBSTACLE_THROUGH if ob.through else OBSTACLE_NEAR
			length := ob.to - ob.from
			if length < 0 do length += l.length // over a ring's closing
			pieces := max(int(length), 1)
			for k in 0 ..< pieces {
				a, b := ob.from + length * f32(k) / f32(pieces), ob.from + length * f32(k + 1) / f32(pieces)
				overlay_line(o, rails_world(p, rail.track_at(&l, a)), rails_world(p, rail.track_at(&l, b)), red, 4)
			}
			// its name, under those already there
			if q, ok := project_point(o, rails_world(p, rail.track_at(&l, tracks.obstacle_middle(&l, ob)))); ok {
				at, text := q + {12, -8}, tracks.obstacle_name(ob)
				w := draw.canvas_measure(o.canvas, text, UI_TEXT)
				for moved := true; moved; {
					moved = false
					for t in names do if at.x < t.x + t[2] && at.x + w > t.x && abs(at.y - t.y) < UI_TEXT do at.y, moved = t.y + UI_TEXT, true
				}
				append(&names, [3]f32{at.x, at.y, w})
				draw.canvas_text(o.canvas, text, at.x, at.y, UI_TEXT, red)
			}
		}
		for q, n in e.way.tracks[i].points do spot(o, rails_place(p, i, q), 4, colour(e, {.Point, i, n}, RAILS_POINT))
	}

	for t, i in e.way.trains {
		k := tracks.track_index(e.way, t.track)
		if k < 0 do continue
		for s, n in t.stops {
			at := rails_place(p, k, s.at)
			top := at + {0, STOP_POST * ws, 0}
			col := colour(e, {.Stop, i, n}, RAILS_STOP)
			overlay_line(o, at, top, col, 2)
			spot(o, top, 5, col)
			label(o, top, fmt.tprintf("stop %d", n + 1), col)
		}
		what := tracks.Pick{.Train, i, 0}
		run := &e.runs[i]
		if run.train.track == nil {
			at := rails_place(p, k, t.at)
			col := colour(e, what, OVERLAY_PIVOT)
			spot(o, at, 5, col)
			label(o, at, fmt.tprintf("%s: %s", t.id, tracks.problem(e, i, ws)), col)
			continue
		}
		if e.picked != what && e.hover != what do continue
		m := linalg.matrix4_scale([3]f32{ws, ws, ws})
		for c, n in run.train.cars do overlay_box(o, m * rail.car_place(&run.train, n), c.vehicle.lo, c.vehicle.hi, colour(e, what, RAILS_TRAIN), 2 if e.picked == what else 1)
	}

	// what a click would do
	if !p.cursor_ok do return
	#partial switch e.mode {
	case .Draw:
		if e.picked.kind != .Point do break
		t := e.way.tracks[e.picked.i]
		overlay_line(o, rails_place(p, e.picked.i, t.points[0 if e.prepend else len(t.points) - 1]), p.cursor, OVERLAY_PREVIEW, 1)
	case .Train, .Stop:
		if !e.ghost.ok do break
		at := rails_world(p, rail.track_at(&e.lines[e.ghost.track], e.ghost.at))
		top := at + {0, STOP_POST * ws, 0}
		overlay_line(o, at, top, OVERLAY_PREVIEW, 2)
		spot(o, top, 5, OVERLAY_PREVIEW)
		label(o, top, "a train, its front here" if e.mode == .Train else "a stop", OVERLAY_PREVIEW)
	}
}

// What to do next, for the panel.
rails_hint :: proc(e: ^tracks.Editor) -> string {
	switch e.mode {
	case .Draw:
		if e.picked.kind != .Point do return "click where the track begins"
		return "click on; first point: a ring; Enter: done" if !e.prepend else "click on, before the start; Enter: done"
	case .Move:  return "click puts it down, Esc puts it back"
	case .Train: return "click on the track where its front stands"
	case .Stop:  return "click where its front halts"
	case .Select:
	}
	switch {
	case e.running:                 return "running: Space puts them back"
	case len(e.way.tracks) == 0:    return "A draws the first track"
	case len(e.way.vehicles) == 0:  return "drop a locomotive's or a wagon's .glb"
	case len(e.way.trains) == 0:    return "T puts a train on a track"
	case tracks.picked_train(e) >= 0: return "W moves it, H adds a stop, Space runs"
	case e.picked.kind == .Point:   return "W moves it, A draws on from an end"
	case e.picked.kind == .Track:   return "I adds a point at the cursor"
	}
	return "click a track, point, train or stop"
}

// How far along its track a train or a stop of it is, whole metres.
rails_metres :: proc(p: ^Placement, train: int, at: [2]f32) -> f32 {
	e := &p.rails.ed
	k := tracks.track_index(e.way, e.way.trains[train].track)
	if k < 0 || len(e.lines[k].points) < 2 do return 0
	s, _ := rail.track_nearest(&e.lines[k], at / p.world_scale)
	return math.round(s)
}
