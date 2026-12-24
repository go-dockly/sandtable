package gameplay

// The gameplay on the level's map, asked of the game itself: what cannot work,
// where the guards walk, what one sees, and a look at them walking.

import "core:fmt"
import "core:math"
import "core:strings"

import "cmd:actors"
import "cmd:game"
import "cmd:gamemap"
import "cmd:geom"
import "cmd:mission"
import "cmd:nav"

Note :: struct {
	who:  Pick,
	bad:  bool, // the mission does not work; else only worth knowing
	text: string,
}

// What a guard walks from one of his points to the next.
Way :: struct {
	guard:  int,
	points: [][3]f32, // map metres, height last
}

Check :: struct {
	notes: [dynamic]Note,
	ways:  [dynamic]Way,
}

check_destroy :: proc(c: ^Check) {
	for n in c.notes do delete(n.text)
	for w in c.ways do delete(w.points)
	delete(c.notes)
	delete(c.ways)
	c^ = {}
}

// As the export writes it and the game reads it, on this map. The map is
// borrowed and must outlive it; the rest is allocated: mission_free.
@(private)
mission_of :: proc(g: Gameplay, m: ^gamemap.Map) -> (lvl: mission.Mission) {
	point :: proc(m: ^gamemap.Map, p: [2]f32) -> geom.Point {
		q := on_map(m, p)
		return {q.x, q.y}
	}
	lvl.game_map = m^
	if p, has := g.spawn.?; has do lvl.player_spawn = point(m, p)
	if o, has := g.objective.?; has {
		q := point(m, o.at)
		lvl.objective = {id = "objective", x = q.x, y = q.y}
	}
	if x, has := g.extraction.?; has {
		q := point(m, x.at)
		lvl.extraction = {q.x, q.y, x.radius}
	}
	lvl.guards = make([]mission.Guard_Def, len(g.guards))
	for it, i in g.guards {
		patrol := make([]geom.Point, len(it.patrol))
		for p, k in it.patrol do patrol[k] = point(m, p)
		lvl.guards[i] = {height = it.height, facing = it.facing - m.frame.yaw, speed = it.speed, pause_duration = it.pause, patrol = patrol}
	}
	return
}

@(private)
mission_free :: proc(lvl: ^mission.Mission) {
	for g in lvl.guards do delete(g.patrol)
	delete(lvl.guards)
	lvl^ = {}
}

// A place in map metres.
on_map :: proc(m: ^gamemap.Map, p: [2]f32) -> [2]f32 {
	return gamemap.world_to_map(m.frame, {p.x, 0, p.y}).xy
}

// The roof a cursor is on: the height of the floor there if it is one above
// the ground and the cursor meets something about as high (map metres). About:
// the map's roofs are flat, the capture's need not be.
roof_at :: proc(m: ^gamemap.Map, p: [2]f32, height: f32) -> (floor: f32, ok: bool) {
	x, y, inside := gamemap.cell_of(m, on_map(m, p))
	if !inside do return 0, false
	for l in gamemap.layers_at(m, x, y) do if l > 0 {
		h, _ := gamemap.height(m, {l, i32(x), i32(y)})
		if abs(h - height) < 1.5 do return h, true
	}
	return 0, false
}

// Everything that is wrong with it, and the ways the guards walk.
check :: proc(g: Gameplay, m: ^gamemap.Map) -> (c: Check) {
	if is_empty(g) do return
	lvl := mission_of(g, m)
	defer mission_free(&lvl)
	say :: proc(c: ^Check, who: Pick, bad: bool, format: string, args: ..any) {
		append(&c.notes, Note{who, bad, fmt.aprintf(format, ..args)})
	}
	// fits: a body can stand there; h: the floor
	stand :: proc(lvl: ^mission.Mission, p: geom.Point, height: f32, guard: bool) -> (h: f32, why: string) {
		b := mission.bounds(lvl)
		if p.x < 0 || p.y < 0 || p.x >= b.width || p.y >= b.depth do return 0, "is off the map"
		floor, ok := mission.floor_at(lvl, p, height)
		if !ok do return 0, "has no room to stand"
		if blocked, _ := mission.step_collides(lvl, p, mission.MAP_BODY_RADIUS, floor, guard); blocked do return floor, "has no room to stand"
		return floor, ""
	}

	// ---- the player's way ------------------------------------------------------
	spawn, has_spawn := lvl.player_spawn, g.spawn != nil
	start_ok := false
	if !has_spawn {
		say(&c, {}, false, "no start yet: the export takes open ground in the middle")
	} else {
		_, why := stand(&lvl, spawn, 0, false)
		start_ok = why == ""
		if !start_ok do say(&c, {.Start, 0, 0}, true, "the start %s", why)
	}
	if g.objective != nil && start_ok {
		o := geom.Point{lvl.objective.x, lvl.objective.y}
		if !reachable(&lvl, spawn, o, game.OBJECTIVE_INTERACT_RADIUS) do say(&c, {.Objective, 0, 0}, true, "no way from the start to the objective")
	}
	if g.extraction == nil {
		say(&c, {}, false, "no way out yet: the mission cannot be won")
	} else if start_ok && !reachable(&lvl, spawn, {lvl.extraction.x, lvl.extraction.y}, lvl.extraction.radius) {
		say(&c, {.Exit, 0, 0}, true, "no way from the start to the way out")
	}

	// ---- the guards --------------------------------------------------------------
	for it, i in lvl.guards {
		id := g.guards[i].id
		fits := make([]bool, len(it.patrol), context.temp_allocator)
		floor: f32
		for p, k in it.patrol {
			h, why := stand(&lvl, p, it.height, true)
			if k == 0 do floor = h
			fits[k] = why == ""
			if !fits[k] do say(&c, {.Point, i, k}, true, "%s, point %d %s", id, k + 1, why)
		}
		for p, k in it.patrol {
			to := (k + 1) % len(it.patrol)
			if to == k || !fits[k] || !fits[to] do continue
			h, _ := mission.floor_at(&lvl, p, it.height)
			path := nav.find_path(&lvl, p, it.patrol[to], start_h = h, goal_h = it.height, guard = true)
			defer nav.path_destroy(&path)
			if !path.found {
				say(&c, {.Point, i, to}, true, "%s finds no way from point %d to %d", id, k + 1, to + 1)
				continue
			}
			points := make([][3]f32, len(path.points))
			for q, n in path.points do points[n] = {q.x, q.y, path.heights[n]}
			append(&c.ways, Way{i, points})
		}
		if start_ok && fits[0] {
			s, co := math.sincos(math.to_radians(it.facing))
			player_h, _ := mission.floor_at(&lvl, spawn)
			if actors.guard_can_see(it.patrol[0], {co, s}, spawn, &lvl, actors.VISION_DEFAULT, observer_h = floor, target_h = player_h) {
				say(&c, {.Guard, i, 0}, false, "%s sees the start", id)
			}
		}
	}
	return
}

// Whether someone gets from a place on the ground to within `reach` metres of
// another.
@(private)
reachable :: proc(lvl: ^mission.Mission, from, to: geom.Point, reach: f32) -> bool {
	m := &lvl.game_map
	x0, y0 := int((to.x - reach) / m.cell), int((to.y - reach) / m.cell)
	x1, y1 := int((to.x + reach) / m.cell), int((to.y + reach) / m.cell)
	misses := 0
	for y in max(y0, 0) ..= min(y1, m.h - 1) do for x in max(x0, 0) ..= min(x1, m.w - 1) {
		c := gamemap.cell_centre(m, x, y)
		if math.hypot(c.x - to.x, c.y - to.y) > reach || !gamemap.standable(m, {0, i32(x), i32(y)}, mission.MAP_AGENT) do continue
		path := nav.find_path(lvl, from, {c.x, c.y})
		defer nav.path_destroy(&path)
		if path.found do return true
		// a search that fails has looked everywhere: a few places in a closed
		// yard say it as well as all of them
		misses += 1
		if misses == 8 do return false
	}
	return false
}

// The outline of what a guard sees, as lines between the cells of the map he
// sees and those he does not: past a house, over a low wall, and from a roof
// not what is right under it. at, h: where he stands, map metres; facing: map
// degrees. Lines in map metres, height last. Temp allocated.
sight :: proc(m: ^gamemap.Map, at: [2]f32, h, facing: f32) -> [][2][3]f32 {
	half := math.acos(actors.VISION_DEFAULT.fov_cos)
	range := actors.VISION_DEFAULT.range
	seen := make([]bool, m.w * m.h, context.temp_allocator)
	gamemap.visible(m, gamemap.eye_point({at.x, at.y, h}, .Standing), math.to_radians(facing), 2 * half, range, seen)
	out := make([dynamic][2][3]f32, context.temp_allocator)
	reach := int(range / m.cell) + 2
	cx, cy, _ := gamemap.cell_of(m, at)
	for y in max(cy - reach, 0) ..= min(cy + reach, m.h - 1) do for x in max(cx - reach, 0) ..= min(cx + reach, m.w - 1) {
		if !seen[y * m.w + x] do continue
		n, _ := gamemap.node_at(m, {(f32(x) + 0.5) * m.cell, (f32(y) + 0.5) * m.cell, 0})
		floor, _ := gamemap.height(m, n)
		x0, y0, x1, y1 := f32(x) * m.cell, f32(y) * m.cell, f32(x + 1) * m.cell, f32(y + 1) * m.cell
		hidden :: proc(m: ^gamemap.Map, seen: []bool, x, y: int) -> bool {
			return x < 0 || y < 0 || x >= m.w || y >= m.h || !seen[y * m.w + x]
		}
		if hidden(m, seen, x - 1, y) do append(&out, [2][3]f32{{x0, y0, floor}, {x0, y1, floor}})
		if hidden(m, seen, x + 1, y) do append(&out, [2][3]f32{{x1, y0, floor}, {x1, y1, floor}})
		if hidden(m, seen, x, y - 1) do append(&out, [2][3]f32{{x0, y0, floor}, {x1, y0, floor}})
		if hidden(m, seen, x, y + 1) do append(&out, [2][3]f32{{x0, y1, floor}, {x1, y1, floor}})
	}
	return out[:]
}

// ---------------------------------------------------------------------------
// The guards on their rounds, for a look
// ---------------------------------------------------------------------------

// The mission runs with a player who only stands at the start. Without trains.
Run :: struct {
	on:      bool,
	world:   game.World,
	seconds: f32,
	spotted: f32, // when the first guard was sure he saw him; below 0: none was
	by:      int,
}

run_start :: proc(r: ^Run, g: Gameplay, m: ^gamemap.Map) {
	run_stop(r)
	r.on, r.spotted = true, -1
	r.world = game.world_init(mission_of(g, m))
}

run_stop :: proc(r: ^Run) {
	if !r.on do return
	actors.guards_destroy(r.world.guards)
	mission.traffic_destroy(&r.world.level.traffic)
	mission_free(&r.world.level)
	r^ = {}
}

run_update :: proc(r: ^Run, has_start: bool, dt: f32) {
	if !r.on || r.world.outcome != .PLAYING do return
	r.seconds += dt
	if has_start do game.update(&r.world, {}, dt)
	else do actors.guard_update(r.world.guards, &r.world.level, dt)
	if r.spotted < 0 do for it, i in r.world.guards do if it.awareness.state == .ALERTED {
		r.spotted, r.by = r.seconds, i
	}
}

// How that went, for the panel. Temp allocated.
run_text :: proc(r: Run, g: Gameplay) -> string {
	if r.spotted < 0 do return fmt.tprintf("%.0f s, nobody sees the start", r.seconds) if g.spawn != nil else fmt.tprintf("%.0f s", r.seconds)
	caught := ", and gets him" if r.world.outcome == .FAILED else ""
	return strings.concatenate({fmt.tprintf("%s sees him at the start after %.0f s", g.guards[r.by].id, r.spotted), caught}, context.temp_allocator)
}
