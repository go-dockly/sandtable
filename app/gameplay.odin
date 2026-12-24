package main

// The start, the objective, the way out and the guards on the window's side:
// mouse, keys, drawing. What they are, how they are edited and what is wrong
// with them is gameplay/ (no window, `odin test gameplay`), which asks the
// game's own code on the level's gameplay map.
//
//   2              edit them / back to the objects. While it is on, the mouse
//                  and these keys are theirs:
//   A              a guard: the first click is where he stands, each further
//                  one a point of his round. With a point of his selected the
//                  round goes on from there
//   Enter, Esc     done; Esc then deselects
//   T O H          the start, the objective, the way out: a click puts it there
//   click          select a point, a guard, the start ..
//   W              move what is selected, a guard with his whole round
//   I              a point more in the selected guard's round, at the cursor
//   , .            turn the selected guard 15 degrees (shift: 90)
//   Delete / Bksp  delete what is selected
//   Space          the guards walk, as in the game / back
//   ctrl+Z, +shift undo, redo: of these only
//
// Speed, pauses and the size of the way out are in the panel. A click on a
// roof one can walk on (a map edit, walkableRoof) puts a guard up there.

import "core:fmt"
import "core:math"
import "core:math/linalg"
import "core:os"

import "../../owgpu/draw"
import "../../owgpu/window"
import "cmd:gamemap"

import "../editor"
import "../gameplay"
import "../scene"
import "../terrain"

Play :: struct {
	ed:      gameplay.Editor,
	on:      bool, // the mouse and keys are theirs
	place:   gameplay.Place, // the cursor, while it is on
	check:   gameplay.Check,
	checked: Play_Key,
	walk:    bool, // Space: the guards are to walk
	run:     gameplay.Run,
	base:    bool, // mission.base.json has some of it, and the level has none: to be taken over
	speed, pause, radius: f32, // the panel's sliders
}

// What the check was made with.
Play_Key :: struct {
	version, maps: int,
}

play_destroy :: proc(y: ^Play) {
	gameplay.run_stop(&y.run)
	gameplay.check_destroy(&y.check)
	gameplay.destroy_editor(&y.ed)
	y^ = {}
}

// Which of the three the mouse and keys are for. Each is left tidily.
Tool :: enum {
	Objects,
	Tracks,
	Gameplay,
}

tool :: proc(p: ^Placement) -> Tool {
	return .Tracks if p.rails.on else .Gameplay if p.play.on else .Objects
}

// The tool, or back to the objects if it is in hand.
tool_toggle :: proc(p: ^Placement, lv: ^Level_State, to: Tool) {
	was := tool(p)
	if was == .Tracks do rails_toggle(p)
	if was == .Gameplay do play_leave(p)
	if was == to do return
	if to == .Tracks do rails_toggle(p)
	if to == .Gameplay do play_enter(p, lv)
}

@(private = "file")
play_enter :: proc(p: ^Placement, lv: ^Level_State) {
	y := &p.play
	y.on = true
	p.hover = 0
	if p.ed.mode != .Select do editor.cancel(&p.ed)
	editor.select(&p.ed, 0)
	y.base = false
	if !gameplay.is_empty(y.ed.g) do return
	if data, ok := play_base(lv); ok {
		g, read := scene.import_gameplay(data, {size = {1, 1}}, 1, nil, context.temp_allocator)
		y.base = read && !gameplay.is_empty(g)
	}
}

@(private = "file")
play_leave :: proc(p: ^Placement) {
	y := &p.play
	y.on = false
	if y.ed.mode != .Select do gameplay.cancel(&y.ed)
	y.ed.hover = {}
	y.walk = false
	gameplay.run_stop(&y.run)
}

// The level's mission.base.json. Temp allocated.
@(private = "file")
play_base :: proc(lv: ^Level_State) -> (data: []byte, ok: bool) {
	base := "mission.base.json"
	if g, has := lv.game.?; has do base = g.base
	if base == "" do return nil, false
	path := scene.resolve(lv.path, base, context.temp_allocator)
	if !os.exists(path) do return nil, false
	read, err := os.read_entire_file(path, context.temp_allocator)
	return read, err == nil
}

// What mission.base.json has, into the level.
play_import :: proc(lv: ^Level_State, p: ^Placement, wt: World_Terrain, wm: ^World_Map) {
	g, ok := level_game(lv, p, wt)
	data, there := play_base(lv)
	if !ok || !there || !wm.ok do return
	got, read := scene.import_gameplay(data, g, p.world_scale, wm.m.frame)
	if !read {
		level_say(lv, true, "mission.base.json is not a mission")
		return
	}
	gameplay.replace(&p.play.ed, got)
	p.play.base = false
	level_say(lv, false, "taken over from mission.base.json, which stays as it is: %s", play_text(got))
}

// "start, objective, 3 guards". Temp allocated.
play_text :: proc(g: gameplay.Gameplay) -> string {
	n := len(g.guards)
	text := fmt.tprintf("%s%s%s%s",
		"start, " if g.spawn != nil else "", "objective, " if g.objective != nil else "",
		"way out, " if g.extraction != nil else "",
		fmt.tprintf("%d guard%s, ", n, "" if n == 1 else "s") if n > 0 else "")
	return text[:len(text) - 2] if len(text) > 0 else "nothing"
}

play_keys :: proc(ui: ^Ui, lv: ^Level_State, p: ^Placement) {
	e := &p.play.ed
	if !window.button_down(.LEFT) do gameplay.release(e)
	if window.cmd_down() {
		if window.pressed(.Z) {
			if window.shift_down() do gameplay.redo(e)
			else do gameplay.undo(e)
		}
		if window.pressed(.Y) do gameplay.redo(e)
		return
	}
	if ui_key(ui, .A) do gameplay.begin_draw(e)
	if ui_key(ui, .T) do gameplay.begin_put(e, .Start)
	if ui_key(ui, .O) do gameplay.begin_put(e, .Objective)
	if ui_key(ui, .H) do gameplay.begin_put(e, .Exit)
	if ui_key(ui, .W) do gameplay.begin_move(e)
	if window.pressed(.I) && p.cursor_ok && !gameplay.insert(e, p.play.place) do level_say(lv, true, "whose round? Select a guard first")
	step := ROTATE_STEP_COARSE if window.shift_down() else ROTATE_STEP
	if ui_key(ui, .COMMA) do gameplay.turn(e, -step)
	if ui_key(ui, .PERIOD) do gameplay.turn(e, step)
	if ui_key(ui, .DELETE) || window.pressed(.BACKSPACE) do gameplay.erase(e)
	if window.pressed(.ESCAPE) || window.pressed(.ENTER) && e.mode == .Draw do gameplay.cancel(e)
	if ui_key(ui, .SPACE) do p.play.walk = !p.play.walk // play_run sees to it
}

// The mouse, once a frame, after play_update. ray_ok: as for the objects.
play_mouse :: proc(p: ^Placement, o: Overlay, ray: editor.Ray, ray_ok: bool, mouse: [2]f32, wt: World_Terrain, wm: ^World_Map) {
	y := &p.play
	e := &y.ed
	clicked := editor.click_update(&p.click, window.button_down(.LEFT), mouse)
	p.cursor_ok, e.hover = false, {}
	if !ray_ok do return

	// a roof one can walk on, or the ground behind whatever is in front of it
	ws := p.world_scale
	if wt.ok && wm.ok {
		if hit, _, ok := terrain.raycast(wt.t, ray.origin, ray.dir, .Surface); ok {
			if floor, up := gameplay.roof_at(&wm.m, hit.xz, (hit.y - wm.m.frame.ground) / ws); up {
				p.cursor, p.cursor_ok, y.place = hit, true, {hit.xz, floor}
			}
		}
	}
	if !p.cursor_ok {
		p.cursor, p.cursor_ok = cursor_ground(ray, wt.t, wt.ok, p.start.ground)
		y.place = {p.cursor.xz, 0}
	}
	if e.mode == .Select || e.mode == .Draw do e.hover = play_pick(p, o, wt, wm, mouse)
	if !p.cursor_ok || y.run.on do return
	gameplay.follow(e, y.place)
	if clicked do gameplay.click(e, y.place, e.hover)
}

// The map, the check and the run, as things stand now. Once a frame while it
// is on, before the mouse and again after it; and on an export.
play_update :: proc(d: ^Draw, p: ^Placement, wt: World_Terrain, wm: ^World_Map, lv: ^Level_State) {
	y := &p.play
	if y.ed.mode == .Move do return // when it is put down
	world_map_fresh(d, wm, lv, p, wt)
	key := Play_Key{y.ed.version, wm.builds}
	if key != y.checked {
		y.checked = key
		// the run stands on the map as it was
		y.walk = false
		gameplay.run_stop(&y.run)
		gameplay.check_destroy(&y.check)
		if wm.ok do y.check = gameplay.check(y.ed.g, &wm.m)
	}
}

// The guards walk, or stand where they begin again. After play_update.
play_run :: proc(p: ^Placement, wm: ^World_Map, dt: f32) {
	y := &p.play
	if y.walk && !y.run.on {
		if !wm.ok || len(y.ed.g.guards) == 0 {
			y.walk = false
			return
		}
		if y.ed.mode != .Select do gameplay.cancel(&y.ed)
		gameplay.run_start(&y.run, y.ed.g, &wm.m)
	}
	if !y.walk do gameplay.run_stop(&y.run)
	gameplay.run_update(&y.run, y.ed.g.spawn != nil, dt)
}

// ---------------------------------------------------------------------------
// Drawing
// ---------------------------------------------------------------------------

PLAY_START  :: [4]u8{70, 150, 255, 255}
PLAY_GOAL   :: [4]u8{255, 205, 60, 255}
PLAY_EXIT   :: [4]u8{90, 220, 110, 255}
PLAY_GUARD  :: [4]u8{255, 105, 90, 255}
PLAY_ALERT  :: [4]u8{255, 160, 40, 255}
PLAY_SIGHT  :: [4]u8{255, 120, 100, 200}

HEAD :: f32(1.7) // metres

// Where a place's floor is in the world. The game takes the ground, and a roof
// where there is no other floor.
play_world :: proc(p: ^Placement, wt: World_Terrain, wm: ^World_Map, at: [2]f32, floor: f32 = 0) -> [3]f32 {
	if wm.ok {
		q := gameplay.on_map(&wm.m, at)
		if n, on := gamemap.node_at(&wm.m, {q.x, q.y, floor}); on && n.layer > 0 {
			h, _ := gamemap.height(&wm.m, n)
			return {at.x, wm.m.frame.ground + h * p.world_scale, at.y}
		}
	}
	h := p.start.ground
	if wt.ok do h, _ = terrain.sample_height(wt.t, at.x, at.y)
	return {at.x, h, at.y}
}

// Everybody and everything, into the scene pass: they are part of the level.
play_draw :: proc(d: ^Draw, p: ^Placement, wt: World_Terrain, wm: ^World_Map) {
	if !p.visible do return
	y := &p.play
	g := y.ed.g
	ws := p.world_scale
	up := [3]f32{0, ws, 0}
	man :: proc(d: ^Draw, foot, up: [3]f32, ws: f32, colour: [4]u8) {
		draw.shape_capsule(&d.solid, foot + up * 0.35, foot + up * (HEAD - 0.35), 0.35 * ws, colour)
	}
	if at, has := g.spawn.?; has do man(d, play_world(p, wt, wm, at), up, ws, PLAY_START)
	if o, has := g.objective.?; has do draw.shape_box(&d.solid, play_world(p, wt, wm, o.at) + up * 0.5, {ws, ws, ws}, PLAY_GOAL)
	if y.run.on {
		for it in y.run.world.guards {
			foot := gamemap.map_to_world(wm.m.frame, {it.position.x, it.position.y, it.h})
			man(d, foot, up, ws, PLAY_GUARD if it.awareness.state == .UNAWARE else PLAY_ALERT)
		}
		return
	}
	for it in g.guards do man(d, play_world(p, wt, wm, it.patrol[0], it.height), up, ws, PLAY_GUARD)
}

play_pick :: proc(p: ^Placement, o: Overlay, wt: World_Terrain, wm: ^World_Map, mouse: [2]f32) -> (hit: gameplay.Pick) {
	y := &p.play
	g := y.ed.g
	best := RAILS_REACH
	near :: proc(o: Overlay, a, b: [3]f32, mouse: [2]f32, best: ^f32, hit: ^gameplay.Pick, what: gameplay.Pick) {
		p0, ok0 := project_point(o, a)
		p1, ok1 := project_point(o, b)
		if !ok0 || !ok1 do return
		way := p1 - p0
		u := clamp(linalg.dot(mouse - p0, way) / max(linalg.dot(way, way), 1e-6), 0, 1)
		if d := linalg.length(p0 + way * u - mouse); d < best^ do best^, hit^ = d, what
	}
	for it, i in g.guards do for q, n in it.patrol {
		at := play_world(p, wt, wm, q, it.height)
		near(o, at, at, mouse, &best, &hit, {.Point, i, n})
	}
	if y.ed.mode == .Draw do return
	up := [3]f32{0, HEAD * p.world_scale, 0}
	for what in ([]gameplay.Kind{.Start, .Objective, .Exit}) do if at, has := gameplay.place_of(g, {what, 0, 0}); has {
		foot := play_world(p, wt, wm, at)
		near(o, foot, foot + (up if what != .Exit else 0), mouse, &best, &hit, {what, 0, 0})
	}
	if hit.kind != .None do return
	for it, i in g.guards {
		foot := play_world(p, wt, wm, it.patrol[0], it.height)
		near(o, foot, foot + up, mouse, &best, &hit, {.Guard, i, 0})
	}
	if hit.kind != .None || !wm.ok do return
	for w in y.check.ways do if w.guard < len(g.guards) do for k in 1 ..< len(w.points) {
		near(o, gamemap.map_to_world(wm.m.frame, w.points[k - 1]), gamemap.map_to_world(wm.m.frame, w.points[k]), mouse, &best, &hit, {.Guard, w.guard, 0})
	}
	return
}

play_overlay :: proc(o: Overlay, p: ^Placement, wt: World_Terrain, wm: ^World_Map) {
	y := &p.play
	if !y.on || !p.visible do return
	e := &y.ed
	g := e.g
	ws := p.world_scale
	up := [3]f32{0, ws, 0}

	bad :: proc(y: ^Play, what: gameplay.Pick) -> bool {
		for n in y.check.notes do if n.bad && n.who == what do return true
		return false
	}
	colour :: proc(y: ^Play, what: gameplay.Pick, plain: [4]u8) -> [4]u8 {
		e := &y.ed
		if e.picked == what do return OVERLAY_PREVIEW if e.mode == .Move else OVERLAY_SELECTED
		if e.hover == what do return OVERLAY_HOVER
		return OBSTACLE_THROUGH if bad(y, what) else plain
	}
	spot :: proc(o: Overlay, at: [3]f32, half: f32, col: [4]u8) {
		if q, ok := project_point(o, at); ok {
			draw.canvas_rect(o.canvas, q.x - half - 1, q.y - half - 1, 2 * half + 2, 2 * half + 2, {20, 21, 25, 255})
			draw.canvas_rect(o.canvas, q.x - half, q.y - half, 2 * half, 2 * half, col)
		}
	}
	label :: proc(o: Overlay, at: [3]f32, text: string, col: [4]u8) {
		if q, ok := project_point(o, at); ok do draw.canvas_text(o.canvas, text, q.x + 9, q.y - 14, UI_TEXT, col)
	}
	circle :: proc(o: Overlay, p: ^Placement, wt: World_Terrain, wm: ^World_Map, at: [2]f32, radius: f32, col: [4]u8) {
		was: [3]f32
		for k in 0 ..= 48 {
			s, c := math.sincos(f32(k) * math.TAU / 48)
			q := play_world(p, wt, wm, at + {c, s} * radius * p.world_scale)
			if k > 0 do overlay_line(o, was, q, col, 2)
			was = q
		}
	}
	sight :: proc(o: Overlay, wm: ^World_Map, at: [2]f32, h, facing: f32) {
		for line in gameplay.sight(&wm.m, at, h, facing) {
			overlay_line(o, gamemap.map_to_world(wm.m.frame, line[0]), gamemap.map_to_world(wm.m.frame, line[1]), PLAY_SIGHT, 1)
		}
	}

	if at, has := g.spawn.?; has {
		foot := play_world(p, wt, wm, at)
		col := colour(y, {.Start, 0, 0}, PLAY_START)
		spot(o, foot, 4, col)
		label(o, foot + up * HEAD, "start", col)
	}
	if ob, has := g.objective.?; has {
		foot := play_world(p, wt, wm, ob.at)
		col := colour(y, {.Objective, 0, 0}, PLAY_GOAL)
		spot(o, foot, 4, col)
		label(o, foot + up, "objective", col)
	}
	if x, has := g.extraction.?; has {
		foot := play_world(p, wt, wm, x.at)
		col := colour(y, {.Exit, 0, 0}, PLAY_EXIT)
		circle(o, p, wt, wm, x.at, x.radius, col)
		spot(o, foot, 4, col)
		label(o, foot, "way out", col)
	}

	if y.run.on {
		for it, i in y.run.world.guards {
			foot := gamemap.map_to_world(wm.m.frame, {it.position.x, it.position.y, it.h})
			sight(o, wm, {it.position.x, it.position.y}, it.h, math.to_degrees(math.atan2(it.facing.y, it.facing.x)))
			label(o, foot + up * HEAD, g.guards[i].id, PLAY_GUARD if it.awareness.state == .UNAWARE else PLAY_ALERT)
		}
		return
	}

	// the ways they walk; while something is moved, only from point to point
	if e.mode != .Move && wm.ok {
		for w in y.check.ways do if w.guard < len(g.guards) {
			col := colour(y, {.Guard, w.guard, 0}, PLAY_GUARD)
			for k in 1 ..< len(w.points) do overlay_line(o, gamemap.map_to_world(wm.m.frame, w.points[k - 1]), gamemap.map_to_world(wm.m.frame, w.points[k]), col, 2 if gameplay.picked_guard(e) == w.guard else 1)
		}
	}
	for it, i in g.guards {
		this := gameplay.picked_guard(e) == i
		foot := play_world(p, wt, wm, it.patrol[0], it.height)
		if e.mode == .Move do for q, n in it.patrol {
			to := (n + 1) % len(it.patrol)
			overlay_line(o, play_world(p, wt, wm, q, it.height), play_world(p, wt, wm, it.patrol[to], it.height), PLAY_GUARD, 1)
		}
		for q, n in it.patrol {
			at := play_world(p, wt, wm, q, it.height)
			col := colour(y, {.Point, i, n}, PLAY_GUARD)
			spot(o, at, 4, col)
			if this && len(it.patrol) > 1 do label(o, at, fmt.tprintf("%d", n + 1), col)
		}
		head := colour(y, {.Guard, i, 0}, PLAY_GUARD)
		label(o, foot + up * HEAD, it.id, head)
		// which way he looks, and what he sees
		s, c := math.sincos(math.to_radians(it.facing))
		overlay_line(o, foot + up * 1.5, foot + up * 1.5 + [3]f32{c, 0, s} * 2 * ws, head, 2)
		if this && wm.ok && e.mode != .Draw {
			at := gameplay.on_map(&wm.m, it.patrol[0])
			h := it.height
			if h == 0 do h = (foot.y - wm.m.frame.ground) / ws
			sight(o, wm, at, h, it.facing - wm.m.frame.yaw)
		}
	}

	if !p.cursor_ok do return
	#partial switch e.mode {
	case .Draw:
		if e.picked.kind != .Point do break
		it := g.guards[e.picked.i]
		overlay_line(o, play_world(p, wt, wm, it.patrol[e.picked.n], it.height), p.cursor, OVERLAY_PREVIEW, 1)
	case .Put:
		spot(o, p.cursor, 5, OVERLAY_PREVIEW)
		label(o, p.cursor, gameplay.name(g, {e.putting, 0, 0}), OVERLAY_PREVIEW)
		if e.putting == .Exit {
			x, has := g.extraction.?
			circle(o, p, wt, wm, p.cursor.xz, x.radius if has else gameplay.DEFAULT_RADIUS, OVERLAY_PREVIEW)
		}
	}
}

// What to do next, for the panel.
play_hint :: proc(y: ^Play) -> string {
	e := &y.ed
	if y.run.on do return "Space stops them"
	switch e.mode {
	case .Draw:
		if e.picked.kind != .Point do return "click where he stands"
		return "click on for a round; Enter: done"
	case .Move: return "click puts it down, Esc puts it back"
	case .Put:  return fmt.tprintf("click where %s is", gameplay.name(e.g, {e.putting, 0, 0}))
	case .Select:
	}
	switch {
	case e.g.spawn == nil:                 return "T: where the player starts"
	case len(e.g.guards) == 0:             return "A: the first guard"
	case e.g.extraction == nil:            return "H: the way out"
	case gameplay.picked_guard(e) >= 0:    return "W moves, I a point more, , . turn him"
	case e.picked.kind != .None:           return "W moves it"
	}
	return "click something, or Space: they walk"
}
