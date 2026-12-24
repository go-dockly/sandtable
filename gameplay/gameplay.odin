package gameplay

// Who and what a mission is about: where the player starts, what he is after,
// where he gets out, and the guards on their rounds. Without a window, so it
// can be tested (`odin test gameplay -collection:cmd=../commandos`), like
// tracks/ for the trains.
//
//   gameplay.odin  what a level holds
//   edit.odin      putting, moving and deleting it, undo
//   check.odin     what is wrong with it on the level's map, what a guard sees,
//                  and the guards walking for a look: all in the game's code
//
// Places are world x, z (the capture's units), like the objects': they stay
// where they are on the capture when the game region or the map's yaw change.
// Directions are degrees from world +x towards +z. The export turns both into
// the map's (scene/gameplay.odin).

import "core:fmt"
import "core:strings"

Objective :: struct {
	id:   string,
	kind: string `json:"type"`,
	at:   [2]f32,
}

Extraction :: struct {
	at:     [2]f32,
	radius: f32, // metres
}

Guard :: struct {
	id:     string,
	speed:  f32, // metres a second
	pause:  f32, // seconds at each point
	height: f32, // of the floor his round is on, map metres: a roof; 0: the ground
	facing: f32, // which way he looks before he walks, and at a post
	patrol: [dynamic][2]f32, // round and round; one point is a post
}

Gameplay :: struct {
	spawn:      Maybe([2]f32),
	objective:  Maybe(Objective),
	extraction: Maybe(Extraction),
	guards:     [dynamic]Guard,
}

is_empty :: proc(g: Gameplay) -> bool {
	return g.spawn == nil && g.objective == nil && g.extraction == nil && len(g.guards) == 0
}

clone :: proc(g: Gameplay, allocator := context.allocator) -> (out: Gameplay) {
	context.allocator = allocator
	out = g
	if o, has := g.objective.?; has do out.objective = Objective{strings.clone(o.id), strings.clone(o.kind), o.at}
	out.guards = make([dynamic]Guard, 0, len(g.guards))
	for it in g.guards {
		c := it
		c.id = strings.clone(it.id)
		c.patrol = make([dynamic][2]f32, 0, len(it.patrol))
		append(&c.patrol, ..it.patrol[:])
		append(&out.guards, c)
	}
	return
}

destroy :: proc(g: ^Gameplay, allocator := context.allocator) {
	context.allocator = allocator
	if o, has := g.objective.?; has {
		delete(o.id)
		delete(o.kind)
	}
	for &it in g.guards do destroy_guard(&it)
	delete(g.guards)
	g^ = {}
}

@(private)
destroy_guard :: proc(g: ^Guard) {
	delete(g.id)
	delete(g.patrol)
}

// "guard_1", "guard_2" ..: the first that nobody has. Temp allocated.
fresh_guard_id :: proc(g: Gameplay) -> string {
	outer: for n := 1; ; n += 1 {
		id := fmt.tprintf("guard_%d", n)
		for it in g.guards do if it.id == id do continue outer
		return id
	}
}
