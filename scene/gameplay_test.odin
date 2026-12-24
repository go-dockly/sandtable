package scene

// odin test scene: the start, the objective, the way out and the guards in the
// level and in the mission

import "core:encoding/json"
import "core:strings"
import "core:testing"

import "../editor"
import "../gameplay"
import "cmd:gamemap"
import "cmd:mission"

GAMEPLAY :: `{
  "spawn": [0.1, 0.1],
  "objective": {"id": "plans", "type": "retrieve", "at": [0.3, 0.2]},
  "extraction": {"at": [0.4, 0.3], "radius": 5.5},
  "guards": [
    {"id": "gate", "speed": 3.5, "pause": 2, "facing": 90, "patrol": [[0.2, 0.1], [0.2, 0.3]]},
    {"id": "tower", "speed": 3, "pause": 0, "height": 6, "facing": 10, "patrol": [[0.3, 0.3]]}
  ]
}`

@(private = "file")
gameplay_of :: proc(t: ^testing.T) -> (g: gameplay.Gameplay) {
	testing.expect(t, json.unmarshal(transmute([]byte)string(GAMEPLAY), &g) == nil)
	return
}

@(test)
gameplay_round_trips :: proc(t: ^testing.T) {
	g := gameplay_of(t)
	defer gameplay.destroy(&g)
	ed: editor.Editor
	defer editor.destroy(&ed)
	h := header()
	h.gameplay = g
	l := build(&ed, nil, h)
	defer destroy(&l)
	text := encode(l)
	defer delete(text)
	back, warnings, err := decode(transmute([]byte)text)
	defer destroy(&back)
	testing.expect(t, err == .None && len(warnings) == 0)
	b := back.gameplay
	o, _ := b.objective.?
	x, _ := b.extraction.?
	testing.expect(t, b.spawn == [2]f32{0.1, 0.1} && o == {"plans", "retrieve", {0.3, 0.2}} && x == {{0.4, 0.3}, 5.5})
	testing.expect(t, len(b.guards) == 2 && b.guards[0].id == "gate" && b.guards[0].speed == 3.5 && b.guards[0].pause == 2 && b.guards[0].facing == 90)
	testing.expect(t, b.guards[0].patrol[1] == {0.2, 0.3} && b.guards[1].height == 6 && len(b.guards[1].patrol) == 1)
	again := encode(back)
	defer delete(again)
	testing.expect(t, again == text)

	// only what there is, and no section without anything
	gameplay.destroy(&l.gameplay)
	none := encode(l)
	defer delete(none)
	testing.expect(t, !strings.contains(none, "gameplay"))
	l.gameplay.spawn = [2]f32{1, 2}
	some := encode(l)
	defer delete(some)
	testing.expect(t, strings.contains(some, `"spawn": [1, 2]`) && !strings.contains(some, "guards"))
	one, _, oerr := decode(transmute([]byte)some)
	defer destroy(&one)
	testing.expect(t, oerr == .None && one.gameplay.spawn == [2]f32{1, 2} && one.gameplay.objective == nil)
}

@(test)
gameplay_is_repaired :: proc(t: ^testing.T) {
	l, warnings, err := decode(transmute([]byte)string(`{"format": "sandtable-level", "version": 1, "worldScale": 1, "gameplay": {
	  "extraction": {"at": [1, 1]},
	  "guards": [{"id": "a", "patrol": [[1, 1]]}, {"id": "b"}, {"id": "a", "speed": 2, "pause": -1, "patrol": [[2, 2]]}]
	}}`))
	defer destroy(&l)
	testing.expect(t, err == .None && len(warnings) == 2)
	g := l.gameplay
	x, _ := g.extraction.?
	testing.expect(t, x.radius == gameplay.DEFAULT_RADIUS)
	testing.expect(t, len(g.guards) == 2 && g.guards[0].speed == gameplay.DEFAULT_SPEED && g.guards[1].id == "guard_1" && g.guards[1].speed == 2 && g.guards[1].pause == 0)
}

@(test)
the_mission_gets_the_gameplay :: proc(t: ^testing.T) {
	p := gameplay_of(t)
	defer gameplay.destroy(&p)
	s := f32(0.005)
	g := Game{origin = {0.05, 0}, size = {100, 80}}
	frame := gamemap.Frame{origin = {0.05, 0}, size = {100, 80}, yaw = 30, world_scale = s}
	base, _ := parse_mission(transmute([]byte)string(`{"playerSpawn": {"x": 1, "y": 1}, "guards": [{"id": "old"}], "routes": [1], "notes": "kept"}`), context.temp_allocator)
	in_ := Export_Input{game = g, world_scale = s, base = base, map_path = "m.json", map_frame = frame, gameplay = p}
	out, stats := export_mission(in_, context.temp_allocator)
	testing.expectf(t, len(stats.replaced) == 2, "%v", stats.replaced)
	testing.expect(t, !strings.contains(out, "old") && strings.contains(out, "kept") && strings.contains(out, "routes"))
	testing.expect_value(t, strings.count(out, "\"guards\""), 1)

	m: mission.Mission // the game's own
	testing.expect(t, json.unmarshal(transmute([]byte)out, &m, allocator = context.temp_allocator) == nil, out)
	at := proc(frame: gamemap.Frame, p: [2]f32, x, y: f32) -> bool {
		q := gamemap.world_to_map(frame, {p.x, 0, p.y})
		return abs(q.x - x) < 1e-2 && abs(q.y - y) < 1e-2
	}
	testing.expect(t, at(frame, {0.1, 0.1}, m.player_spawn.x, m.player_spawn.y))
	testing.expect(t, m.objective.id == "plans" && m.objective.kind == "retrieve" && at(frame, {0.3, 0.2}, m.objective.x, m.objective.y))
	testing.expect(t, m.extraction.radius == 5.5 && at(frame, {0.4, 0.3}, m.extraction.x, m.extraction.y))
	a, b := m.guards[0], m.guards[1]
	testing.expect(t, a.id == "gate" && a.speed == 3.5 && a.pause_duration == 2 && a.height == 0 && len(a.patrol) == 2 && at(frame, {0.2, 0.3}, a.patrol[1].x, a.patrol[1].y))
	testing.expectf(t, a.facing == 60 && b.facing == 340 && b.height == 6, "the map's degrees: %v, %v", a.facing, b.facing)

	// and back, as when a mission written by hand is taken over
	back, ok := import_gameplay(transmute([]byte)out, g, s, frame)
	defer gameplay.destroy(&back)
	testing.expect(t, ok && len(back.guards) == 2)
	spawn, _ := back.spawn.?
	o, _ := back.objective.?
	x, _ := back.extraction.?
	near :: proc(a, b: [2]f32) -> bool {return abs(a.x - b.x) < 1e-4 && abs(a.y - b.y) < 1e-4}
	testing.expect(t, near(spawn, {0.1, 0.1}) && near(o.at, {0.3, 0.2}) && o.id == "plans" && near(x.at, {0.4, 0.3}) && x.radius == 5.5)
	testing.expect(t, near(back.guards[0].patrol[1], {0.2, 0.3}) && back.guards[0].facing == 90 && back.guards[1].facing == 10 && back.guards[1].height == 6)
	nothing, nok := import_gameplay(transmute([]byte)string(`{"notes": "none"}`), g, s, frame)
	testing.expect(t, nok && gameplay.is_empty(nothing))

	// what the level has not, the base's stays
	in_.gameplay = {spawn = [2]f32{0.1, 0.1}}
	out, stats = export_mission(in_, context.temp_allocator)
	testing.expect(t, len(stats.replaced) == 1 && strings.contains(out, "old"))
}
