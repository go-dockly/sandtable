package playing

// The mission played in the editor. The game itself runs: what ctrl+E would
// write is read as commandos reads its missions, and game.update does the rest.
// Nothing is written, and nothing of the level is touched.
//
// No window here: app/playing.odin has the keys, the camera and the drawing.

import "core:encoding/json"
import "core:fmt"
import "core:math"
import "core:math/linalg"
import "core:mem/virtual"

import "cmd:game"
import "cmd:gamemap"
import "cmd:mission"

Session :: struct {
	on:      bool,
	world:   game.World,
	defs:    virtual.Arena, // what the mission's text came to: names, rounds, points
	seconds: f32,
}

// Longer frames are cut: at 18 m/s he would be through a wall.
FRAME_MAX :: f32(0.05)

// text: the mission. dir: its folder, which its models' paths count from. m is
// borrowed and must outlive the session. here: begin at this place of the
// world (x, z) instead of the start. What is wrong, or "" and it runs; temp
// allocated.
start :: proc(s: ^Session, text, dir: string, m: ^gamemap.Map, here: Maybe([2]f32) = nil) -> (problem: string) {
	stop(s)
	if virtual.arena_init_growing(&s.defs) != nil do return "no memory"
	lvl: mission.Mission
	if err := json.unmarshal(transmute([]byte)text, &lvl, allocator = virtual.arena_allocator(&s.defs)); err != nil {
		virtual.arena_destroy(&s.defs)
		return fmt.tprintf("not a mission: %v", err)
	}
	lvl.game_map = m^
	if at, has := here.?; has {
		q := gamemap.world_to_map(m.frame, {at.x, 0, at.y})
		lvl.player_spawn = {q.x, q.y}
	}
	problem = mission.railway_load(&lvl, dir)
	s.world = game.world_init(lvl)
	s.on = true
	if problem == "" && !room(&s.world) do problem = "no room to stand there" if here != nil else "the start has no room to stand"
	if problem != "" do stop(s)
	return
}

stop :: proc(s: ^Session) {
	if !s.on do return
	s.world.level.game_map = {} // the editor's
	game.world_destroy(&s.world)
	virtual.arena_destroy(&s.defs)
	s^ = {}
}

update :: proc(s: ^Session, input: game.Input, dt: f32) {
	if !s.on do return
	if input.restart do s.seconds = 0
	else if s.world.outcome == .PLAYING do s.seconds += min(dt, FRAME_MAX)
	game.update(&s.world, input, min(dt, FRAME_MAX))
}

@(private)
room :: proc(w: ^game.World) -> bool {
	p := w.player
	if _, on := mission.floor_at(&w.level, p.position); !on do return false
	blocked, _ := mission.step_collides(&w.level, p.position, p.radius, p.h)
	return !blocked
}

// ---------------------------------------------------------------------------
// Between the map and the world
// ---------------------------------------------------------------------------

// commandos looks at its map from here, so that W is up and to the right.
GAME_AZIMUTH :: f32(45)

// The keys as commandos has them (W: -y, D: +x of the map) for a view turned
// to `azimuth` in the world: on the screen each goes the way it does there.
steer :: proc(f: gamemap.Frame, azimuth: f32, keys: [2]f32) -> [2]f32 {
	s, c := math.sincos(math.to_radians(azimuth + f.yaw - GAME_AZIMUTH))
	return {c * keys.x + s * keys.y, -s * keys.x + c * keys.y}
}

// Map metres as rail/ and raildraw/ have them (x, height, y) to the world.
to_world :: proc(f: gamemap.Frame) -> matrix[4, 4]f32 {
	o := gamemap.map_to_world(f, 0)
	x := gamemap.map_to_world(f, {1, 0, 0}) - o
	y := gamemap.map_to_world(f, {0, 1, 0}) - o
	h := gamemap.map_to_world(f, {0, 0, 1}) - o
	return matrix[4, 4]f32{
		x.x, h.x, y.x, o.x,
		x.y, h.y, y.y, o.y,
		x.z, h.z, y.z, o.z,
		0, 0, 0, 1,
	}
}

// A direction in the world, as to_world's matrix has it before.
to_map_dir :: proc(f: gamemap.Frame, d: [3]f32) -> [3]f32 {
	m := to_world(f)
	return linalg.normalize0([3]f32{linalg.dot(m[0].xyz, d), linalg.dot(m[1].xyz, d), linalg.dot(m[2].xyz, d)})
}

// ---------------------------------------------------------------------------
// What there is to say
// ---------------------------------------------------------------------------

// What he is after. "" once it is over.
goal :: proc(s: ^Session) -> string {
	w := &s.world
	switch {
	case w.outcome != .PLAYING:         return ""
	case !w.objective_complete:         return "get the objective: E within 4 m of it"
	case w.level.extraction.radius > 0: return "to the way out"
	}
	return "no way out yet: this cannot be won"
}

// How it ended, or what E does here; "" for nothing. bad: it went wrong.
news :: proc(s: ^Session) -> (text: string, bad: bool) {
	w := &s.world
	switch w.outcome {
	case .PLAYING: return game.ride_hint(w), false
	case .SUCCESS: return fmt.tprintf("DONE in %.0f s - R: again", s.seconds), false
	case .FAILED:  return "HIT BY A TRAIN - R: again" if w.run_over else "CAUGHT - R: again", true
	}
	return
}
