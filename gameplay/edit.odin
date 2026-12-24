package gameplay

// Editing, a state machine like the tracks' (tracks/edit.odin), with its own
// undo.
//
//   Select   click a point, a guard, the start, the objective or the way out
//   Draw     a new guard: the first click is where he stands, each further one
//            a point of his round. Enter, Esc or a click on his first point:
//            done. Begun with one of his points selected, his round goes on
//            from there
//   Move     what is selected follows the cursor; a click puts it down, Esc
//            puts it back. A guard moves with his whole round
//   Put      the start, the objective or the way out follows the cursor; a
//            click puts it there. There is one of each

import "core:fmt"
import "core:math"
import "core:math/linalg"
import "core:strings"

Mode :: enum {
	Select,
	Draw,
	Move,
	Put,
}

Kind :: enum {
	None,
	Start,
	Objective,
	Exit,
	Guard, // guards[i], all of him
	Point, // guards[i].patrol[n]
}

Pick :: struct {
	kind: Kind,
	i, n: int,
}

// Where the cursor is: world x, z, and the height of the floor there if that
// is a roof one can walk on (map metres), 0 on the ground.
Place :: struct {
	at:    [2]f32,
	floor: f32,
}

Editor :: struct {
	g:       Gameplay,
	mode:    Mode,
	picked:  Pick,
	hover:   Pick,
	putting: Kind, // Put: what
	before:  Gameplay, // Move: as it was
	version: int, // counts up with every change of g
	undo:    [dynamic]Gameplay,
	redo:    [dynamic]Gameplay,
	held:    bool, // a slider is being dragged: its step is taken
}

HISTORY_MAX :: 200

DEFAULT_SPEED  :: f32(3)
DEFAULT_PAUSE  :: f32(1)
DEFAULT_RADIUS :: f32(4)

destroy_editor :: proc(e: ^Editor) {
	history_clear(&e.undo)
	history_clear(&e.redo)
	delete(e.undo)
	delete(e.redo)
	destroy(&e.before)
	destroy(&e.g)
	e^ = {}
}

// Another level's (taken over), with a fresh history.
reset :: proc(e: ^Editor, g: Gameplay = {}) {
	history_clear(&e.undo)
	history_clear(&e.redo)
	destroy(&e.before)
	destroy(&e.g)
	e.g = g
	e.mode, e.picked, e.hover, e.held = .Select, {}, {}, false
	e.version += 1
}

// In one step that can be undone: mission.base.json taken over.
replace :: proc(e: ^Editor, g: Gameplay) {
	cancel_move(e)
	push_undo(e, e.g)
	e.g = g
	e.mode, e.picked, e.hover = .Select, {}, {}
}

// The guard of what is selected; -1 none.
picked_guard :: proc(e: ^Editor) -> int {
	return e.picked.i if e.picked.kind == .Guard || e.picked.kind == .Point else -1
}

// Where something stands (a guard: his first point).
place_of :: proc(g: Gameplay, p: Pick) -> (at: [2]f32, ok: bool) {
	switch p.kind {
	case .None:
	case .Start:     return g.spawn.?
	case .Objective: return (g.objective.? or_return).at, true
	case .Exit:      return (g.extraction.? or_return).at, true
	case .Guard:     return g.guards[p.i].patrol[0], true
	case .Point:     return g.guards[p.i].patrol[p.n], true
	}
	return
}

// ---------------------------------------------------------------------------
// Modes
// ---------------------------------------------------------------------------

begin_draw :: proc(e: ^Editor) {
	cancel_move(e)
	if e.mode == .Draw || e.picked.kind != .Point do e.picked = {}
	e.mode = .Draw
}

begin_move :: proc(e: ^Editor) -> bool {
	if e.mode == .Move do return true
	if e.mode != .Select || e.picked.kind == .None do return false
	destroy(&e.before)
	e.before = clone(e.g)
	e.mode = .Move
	return true
}

begin_put :: proc(e: ^Editor, what: Kind) {
	cancel_move(e)
	e.mode, e.putting, e.picked = .Put, what, {}
}

// The cursor is at p: what follows it, follows.
follow :: proc(e: ^Editor, p: Place) {
	if e.mode != .Move do return
	switch e.picked.kind {
	case .None:
	case .Start, .Objective, .Exit:
		set_place(&e.g, e.picked.kind, p.at)
	case .Guard:
		g := &e.g.guards[e.picked.i]
		by := p.at - g.patrol[0]
		for &q in g.patrol do q += by
		g.height = p.floor
	case .Point:
		g := &e.g.guards[e.picked.i]
		g.patrol[e.picked.n] = p.at
		if e.picked.n == 0 do g.height = p.floor
	}
	e.version += 1
}

@(private)
set_place :: proc(g: ^Gameplay, what: Kind, at: [2]f32) {
	#partial switch what {
	case .Start:
		g.spawn = at
	case .Objective:
		if o, has := &g.objective.?; has do o.at = at
		else do g.objective = Objective{strings.clone("documents"), strings.clone("retrieve"), at}
	case .Exit:
		if x, has := &g.extraction.?; has do x.at = at
		else do g.extraction = Extraction{at, DEFAULT_RADIUS}
	}
}

click :: proc(e: ^Editor, p: Place, hit: Pick) {
	switch e.mode {
	case .Select:
		e.picked = hit
	case .Move:
		e.mode = .Select
		push_undo(e, e.before)
		e.before = {}
	case .Put:
		checkpoint(e)
		set_place(&e.g, e.putting, p.at)
		e.mode, e.picked = .Select, {e.putting, 0, 0}
	case .Draw:
		if e.picked.kind != .Point {
			checkpoint(e)
			g := Guard{id = strings.clone(fresh_guard_id(e.g)), speed = DEFAULT_SPEED, pause = DEFAULT_PAUSE, height = p.floor}
			append(&g.patrol, p.at)
			append(&e.g.guards, g)
			e.picked = {.Point, len(e.g.guards) - 1, 0}
			return
		}
		if hit.kind == .Point && hit.i == e.picked.i {
			if hit.n == 0 do cancel(e) // round he goes
			return // on another of his points: a slip
		}
		checkpoint(e)
		g := &e.g.guards[e.picked.i]
		if len(g.patrol) == 1 { // he looks where he will go
			d := p.at - g.patrol[0]
			g.facing = wrap(math.to_degrees(math.atan2(d.y, d.x)))
		}
		e.picked.n += 1
		inject_at(&g.patrol, e.picked.n, p.at)
	}
}

@(private)
cancel_move :: proc(e: ^Editor) {
	if e.mode != .Move do return
	destroy(&e.g)
	e.g, e.before = e.before, {}
	e.mode = .Select
	e.version += 1
}

// Esc: out of a mode, then out of the selection.
cancel :: proc(e: ^Editor) {
	switch e.mode {
	case .Select: e.picked = {}
	case .Move:   cancel_move(e)
	case .Put:    e.mode = .Select
	case .Draw:
		e.mode = .Select
		if e.picked.kind == .Point do e.picked = {.Guard, e.picked.i, 0}
	}
}

// ---------------------------------------------------------------------------
// Changes
// ---------------------------------------------------------------------------

// A point more in the selected guard's round, on the leg nearest the cursor.
insert :: proc(e: ^Editor, p: Place) -> bool {
	i := picked_guard(e)
	if e.mode != .Select || i < 0 do return false
	patrol := &e.g.guards[i].patrol
	best, n := max(f32), len(patrol)
	for a, k in patrol {
		// the way back to the first is a leg too, but not of two points: that
		// is the same one
		if k == len(patrol) - 1 && len(patrol) < 3 do break
		b := patrol[(k + 1) % len(patrol)]
		along := b - a
		u := clamp(linalg.dot(p.at - a, along) / max(linalg.dot(along, along), 1e-20), 0, 1)
		if d := linalg.length(a + along * u - p.at); d < best do best, n = d, k + 1
	}
	checkpoint(e)
	inject_at(patrol, n, p.at)
	e.picked = {.Point, i, n}
	return true
}

// Deletes what is selected; a guard with the last of his points.
erase :: proc(e: ^Editor) -> bool {
	cancel_move(e)
	if e.mode != .Select do cancel(e)
	if e.picked.kind == .None do return false
	checkpoint(e)
	p := e.picked
	e.picked = {}
	switch p.kind {
	case .None:
	case .Start:
		e.g.spawn = nil
	case .Objective:
		if o, has := e.g.objective.?; has {
			delete(o.id)
			delete(o.kind)
		}
		e.g.objective = nil
	case .Exit:
		e.g.extraction = nil
	case .Point:
		if len(e.g.guards[p.i].patrol) > 1 {
			ordered_remove(&e.g.guards[p.i].patrol, p.n)
			e.picked = {.Guard, p.i, 0}
			break
		}
		fallthrough
	case .Guard:
		destroy_guard(&e.g.guards[p.i])
		ordered_remove(&e.g.guards, p.i)
	}
	return true
}

// Turns the selected guard, degrees; clockwise from above is more.
turn :: proc(e: ^Editor, by: f32) -> bool {
	i := picked_guard(e)
	if i < 0 || e.mode != .Select do return false
	checkpoint(e)
	e.g.guards[i].facing = wrap(e.g.guards[i].facing + by)
	return true
}

// 0 up to 360, whole tenths: it is typed and read too.
@(private)
wrap :: proc(degrees: f32) -> f32 {
	d := math.mod(math.round(degrees * 10) / 10, 360)
	return d + 360 if d < 0 else d
}

// From the panel's sliders: all of one drag is one step to undo (release).
set_speed :: proc(e: ^Editor, guard: int, speed: f32) {
	if e.g.guards[guard].speed == speed do return
	hold(e)
	e.g.guards[guard].speed = speed
}

set_pause :: proc(e: ^Editor, guard: int, pause: f32) {
	if e.g.guards[guard].pause == pause do return
	hold(e)
	e.g.guards[guard].pause = pause
}

set_radius :: proc(e: ^Editor, radius: f32) {
	x, has := &e.g.extraction.?
	if !has || x.radius == radius do return
	hold(e)
	x.radius = radius
}

@(private)
hold :: proc(e: ^Editor) {
	if !e.held do checkpoint(e)
	else do e.version += 1
	e.held = true
}

// The mouse button is up.
release :: proc(e: ^Editor) {
	e.held = false
}

// ---------------------------------------------------------------------------
// Undo
// ---------------------------------------------------------------------------

@(private)
history_clear :: proc(list: ^[dynamic]Gameplay) {
	for &g in list do destroy(&g)
	clear(list)
}

// Takes `was` over.
@(private)
push_undo :: proc(e: ^Editor, was: Gameplay) {
	if len(e.undo) >= HISTORY_MAX {
		destroy(&e.undo[0])
		ordered_remove(&e.undo, 0)
	}
	append(&e.undo, was)
	history_clear(&e.redo)
	e.version += 1
}

@(private)
checkpoint :: proc(e: ^Editor) {
	push_undo(e, clone(e.g))
}

// Back a step; while moving, the move. Drawing goes on without the last point.
undo :: proc(e: ^Editor) -> bool {
	if e.mode == .Move {
		cancel(e)
		return true
	}
	return step(e, &e.undo, &e.redo)
}

redo :: proc(e: ^Editor) -> bool {
	cancel_move(e)
	return step(e, &e.redo, &e.undo)
}

@(private)
step :: proc(e: ^Editor, from, to: ^[dynamic]Gameplay) -> bool {
	if len(from) == 0 do return false
	append(to, e.g)
	e.g = pop(from)
	e.held, e.hover = false, {}
	e.version += 1
	p := &e.picked
	#partial switch p.kind {
	case .Guard, .Point:
		if p.i >= len(e.g.guards) do p^ = {}
		else if p.kind == .Point do p.n = min(p.n, len(e.g.guards[p.i].patrol) - 1)
	case:
		if _, there := place_of(e.g, p^); !there do p^ = {}
	}
	if e.mode != .Draw do e.mode = .Select
	return true
}

// In words, for the panel. Temp allocated.
name :: proc(g: Gameplay, p: Pick) -> string {
	switch p.kind {
	case .None:
	case .Start:     return "the start"
	case .Objective: return "the objective"
	case .Exit:      return "the way out"
	case .Guard:     return g.guards[p.i].id
	case .Point:     return fmt.tprintf("%s, point %d", g.guards[p.i].id, p.n + 1)
	}
	return "nothing"
}
