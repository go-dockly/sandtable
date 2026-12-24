package main

// The mission played right here, on the capture: 3. What runs is commandos'
// own game on the mission ctrl+E would write (playing/, level_mission); what
// is seen is the level's own look.
//
//   3              play the level as it stands, unsaved changes and all
//   shift+3        begin where the mouse is
//   Esc, 3         back to the editor, which is as it was left
//
// While it runs every key is the game's: none saves, exports or edits.
//
//   WASD           walk, on the screen the way commandos has it
//   ctrl, shift    sneak, run
//   E              interact: the objective, a ladder, a wagon
//   R              from the beginning
//   F              the view stays with him / where it is
//   V              what the guards see
//   drag, arrows, scroll   the view, as ever

import "core:fmt"
import "core:math"
import "core:path/filepath"

import "../../owgpu/draw"
import "../../owgpu/window"
import "cmd:game"
import "cmd:gamemap"
import "cmd:rail"
import "cmd:raildraw"

import "../editor"
import "../gameplay"
import "../pixelart"
import "../playing"
import "../tracks"

Trial :: struct {
	using run: playing.Session,
	machines:  map[^rail.Vehicle]raildraw.Machine, // the editor's, for the game's vehicles: not owned
	follow:    bool,
	sight:     bool,
	// the editor as it was
	iso:       Iso,
	game_cam:  bool,
	visible:   bool,
	palette:   pixelart.Palette,
}

trial_destroy :: proc(y: ^Trial) {
	playing.stop(y)
	delete(y.machines)
	y^ = {}
}

FOLLOW_SPEED :: f32(8) // commandos' camera

// here: begin at this place of the world.
trial_start :: proc(d: ^Draw, lv: ^Level_State, p: ^Placement, cloud_path: string, wt: ^World_Terrain, wm: ^World_Map, iso: ^Iso, game_cam: ^bool, here: Maybe([2]f32)) {
	y := &p.trial
	made, problem := level_mission(d, lv, p, cloud_path, wt, wm, write = false)
	if problem == "" do problem = playing.start(y, made.text, filepath.dir(made.path), &wm.m, here)
	if problem != "" {
		level_say(lv, true, "cannot play: %s", problem)
		return
	}
	// what was being tried or held in the editor is let go
	if p.ed.mode != .Select do editor.cancel(&p.ed)
	if p.play.ed.mode != .Select do gameplay.cancel(&p.play.ed)
	if p.rails.ed.mode != .Select do tracks.cancel(&p.rails.ed)
	p.play.walk = false
	gameplay.run_stop(&p.play.run)
	if p.rails.ed.running {
		p.rails.ed.running = false
		p.rails.ed.version += 1 // back to their start
	}

	clear(&y.machines)
	lvl := &y.world.level
	for v, i in lvl.vehicles {
		path, _ := filepath.join({filepath.dir(made.path), v.model}, context.temp_allocator)
		m := rail_model(d, &p.rails, trial_model(p, v.id, path))
		if m.err == "" do y.machines[&lvl.railway.vehicles[i]] = p.rails.machines[&m.vehicle]
	}

	y.iso, y.game_cam, y.visible, y.palette = iso^, game_cam^, p.visible, d.post.palette
	trial_palette(&d.post.palette)
	y.follow, y.sight = true, false
	game_cam^, p.visible = true, true
	p.cursor_ok, p.hover = false, 0
	iso.target = trial_player(y)
	notes := ""
	for left in made.left_out do notes = fmt.tprintf("%s | %s", notes, left)
	if p.play.ed.g.spawn == nil && here == nil && !made.has_base do notes = fmt.tprintf("%s | no start yet: open ground in the middle", notes)
	level_say(lv, false, "playing %s as it stands%s", lv.title if lv.title != "" else lv.id, notes)
}

// The path the editor has the model under: that one is on the GPU already.
@(private = "file")
trial_model :: proc(p: ^Placement, id, path: string) -> string {
	for v in p.rails.ed.way.vehicles do if v.id == id do return v.path
	return path
}

trial_stop :: proc(d: ^Draw, p: ^Placement, iso: ^Iso, game_cam: ^bool) {
	y := &p.trial
	if !y.on do return
	iso^, game_cam^, p.visible, d.post.palette = y.iso, y.game_cam, y.visible, y.palette
	iso.dragging = false
	playing.stop(y)
	clear(&y.machines)
}

// Where he is in the world, a metre up.
trial_player :: proc(y: ^Trial) -> [3]f32 {
	q := y.world.player
	return gamemap.map_to_world(y.world.level.game_map.frame, {q.position.x, q.position.y, q.h + 1})
}

// Keys and a step of the game; the view goes along. Once a frame while it is
// on, before the camera is made from iso.
trial_update :: proc(p: ^Placement, iso: ^Iso, dt: f32) {
	y := &p.trial
	keys: [2]f32
	if window.down(.W) do keys.y -= 1
	if window.down(.S) do keys.y += 1
	if window.down(.A) do keys.x -= 1
	if window.down(.D) do keys.x += 1
	if window.pressed(.F) do y.follow = !y.follow
	if window.pressed(.V) do y.sight = !y.sight
	playing.update(y, {
		move     = playing.steer(y.world.level.game_map.frame, iso.azimuth, keys),
		sneak    = window.down(.LEFT_CONTROL),
		run      = window.down(.LEFT_SHIFT),
		interact = window.pressed(.E),
		restart  = window.pressed(.R),
	}, dt)
	if y.follow do iso.target += (trial_player(y) - iso.target) * (1 - math.exp(-FOLLOW_SPEED * dt))
}

// ---------------------------------------------------------------------------
// Drawing
// ---------------------------------------------------------------------------

TRIAL_ALARM :: [4]u8{225, 25, 40, 255}
TRIAL_DEAD  :: [4]u8{110, 60, 60, 255}

// The capture's palette knows no commando: a blue one would come out as grey as
// the road, and nobody would see an alert. Theirs are added, in the light and
// in the shade.
@(private = "file")
trial_palette :: proc(p: ^pixelart.Palette) {
	for c in ([][4]u8{PLAY_START, PLAY_GUARD, PLAY_ALERT, TRIAL_ALARM, PLAY_GOAL, TRIAL_DEAD}) do for light in ([]f32{1, 0.7}) {
		if p.count >= len(p.colours) do return
		p.colours[p.count] = [3]f32{f32(c.r), f32(c.g), f32(c.b)} / 255 * light
		p.count += 1
		p.surface = p.count
	}
}

// Everybody and the trains, into the scene pass.
trial_draw :: proc(d: ^Draw, p: ^Placement, view_proj: Mat4) {
	y := &p.trial
	w := &y.world
	f := w.level.game_map.frame
	ws := f.world_scale
	up := [3]f32{0, ws, 0}
	at :: proc(f: gamemap.Frame, x, y, h: f32) -> [3]f32 {return gamemap.map_to_world(f, {x, y, h})}

	q := w.player
	if w.ride.state == .Aboard { // out of sight: a mark over the roof
		top := rail.car_footprint(&w.trains[w.ride.train].train, w.ride.car).top
		draw.shape_sphere(&d.solid, at(f, q.position.x, q.position.y, top + 1), 0.4 * ws, PLAY_START)
	} else {
		foot := at(f, q.position.x, q.position.y, q.h)
		tall: f32 = 1.1 if q.crouched else HEAD
		draw.shape_capsule(&d.solid, foot + up * 0.35, foot + up * (tall - 0.35), 0.35 * ws, PLAY_START)
	}
	for g in w.guards {
		foot := at(f, g.position.x, g.position.y, g.h)
		if g.dead { // lies as he faced
			lie := at(f, g.position.x + g.facing.x * 0.6, g.position.y + g.facing.y * 0.6, g.h) - foot
			draw.shape_capsule(&d.solid, foot + up * 0.3 - lie, foot + up * 0.3 + lie, 0.3 * ws, TRIAL_DEAD)
			continue
		}
		draw.shape_capsule(&d.solid, foot + up * 0.35, foot + up * (HEAD - 0.35), 0.35 * ws, trial_mood(g.awareness.state))
	}
	if o := w.level.objective; o.id != "" && !w.objective_complete {
		floor, _ := gamemap.node_at(&w.level.game_map, {o.x, o.y, 0})
		h, _ := gamemap.height(&w.level.game_map, floor)
		draw.shape_box(&d.solid, at(f, o.x, o.y, h + 0.5), {ws, ws, ws}, PLAY_GOAL)
	}

	if len(w.trains) == 0 do return
	place := playing.to_world(f)
	light := SUN
	light.dir = playing.to_map_dir(f, SUN.dir)
	steam: draw.Shapes
	defer draw.shapes_destroy(&steam)
	for &t in w.trains {
		raildraw.train_add(&d.solid, &t.train, y.machines, view_proj * place, light)
		raildraw.steam_add(&steam, &t.train)
	}
	for v in steam.blend {
		v := v
		v.pos = (place * [4]f32{v.pos.x, v.pos.y, v.pos.z, 1}).xyz
		append(&d.solid.blend, v)
	}
}

@(private = "file")
trial_mood :: proc(state: type_of(game.World{}.guards[0].awareness.state)) -> [4]u8 {
	#partial switch state {
	case .UNAWARE: return PLAY_GUARD
	case .ALERTED: return TRIAL_ALARM
	}
	return PLAY_ALERT
}

// Over the picture: where he is, also behind a house; the way out; what there
// is to say.
trial_overlay :: proc(o: Overlay, p: ^Placement, wm: ^World_Map) {
	y := &p.trial
	w := &y.world
	f := w.level.game_map.frame
	c := o.canvas

	if x := w.level.extraction; x.radius > 0 {
		col := PLAY_EXIT
		if !w.objective_complete do col.a = 110
		was: [3]f32
		for k in 0 ..= 48 {
			s, co := math.sincos(f32(k) * math.TAU / 48)
			q := [2]f32{x.x + co * x.radius, x.y + s * x.radius}
			n, _ := gamemap.node_at(&w.level.game_map, {q.x, q.y, 0})
			h, _ := gamemap.height(&w.level.game_map, n)
			at := gamemap.map_to_world(f, {q.x, q.y, h})
			if k > 0 do overlay_line(o, was, at, col, 2)
			was = at
		}
	}
	if y.sight do for g in w.guards do if !g.dead {
		for line in gameplay.sight(&wm.m, {g.position.x, g.position.y}, g.h, math.to_degrees(math.atan2(g.facing.y, g.facing.x))) {
			overlay_line(o, gamemap.map_to_world(f, line[0]), gamemap.map_to_world(f, line[1]), PLAY_SIGHT, 1)
		}
	}
	if q, ok := project_point(o, trial_player(y) + {0, 1.6 * f.world_scale, 0}); ok && w.ride.state != .Aboard {
		draw.canvas_line(c, q + {-5, -6}, q, 2, PLAY_START)
		draw.canvas_line(c, q + {5, -6}, q, 2, PLAY_START)
	}

	line :: proc(c: ^draw.Canvas, text: string, y: ^f32, size: f32, col: [4]u8) {
		if text == "" do return
		draw.canvas_rect(c, 10, y^ - 4, draw.canvas_measure(c, text, size) + 16, size + 10, {20, 21, 25, 200})
		draw.canvas_text(c, text, 18, y^, size, col)
		y^ += size + 12
	}
	top := f32(14)
	line(c, "Esc: back to the editor   R: again   WASD, ctrl: sneak, shift: run   E: interact   V: what they see   F: the view stays", &top, UI_TEXT, {170, 174, 184, 255})
	line(c, playing.goal(y), &top, UI_TEXT, PLAY_GOAL if !w.objective_complete else PLAY_EXIT)
	news, bad := playing.news(y)
	line(c, news, &top, 22, OBSTACLE_THROUGH if bad else {232, 233, 236, 255})
}

// Whether the mouse is on ground he could begin on, for shift+3.
trial_here :: proc(ray: editor.Ray, ray_ok: bool, p: ^Placement, wt: World_Terrain) -> Maybe([2]f32) {
	if !ray_ok do return nil
	at, ok := cursor_ground(ray, wt.t, wt.ok, p.start.ground)
	return at.xz if ok else nil
}
