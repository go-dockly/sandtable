package scene

// odin test scene: tracks and trains in the level and in the mission

import "core:encoding/json"
import "core:strings"
import "core:testing"

import "../editor"
import "../tracks"
import "cmd:gamemap"
import "cmd:mission"

// A ring with a train of three, and a line with nothing on it.
RAILWAY :: `{
  "vehicles": [{"id": "engine", "path": "../models/engine.glb", "mass": 90}, {"id": "wagon", "path": "../models/wagon.glb"}],
  "tracks": [
    {"id": "ring", "closed": true, "points": [[0.1, 0.1], [0.4, 0.1], [0.4, 0.3], [0.1, 0.3]]},
    {"id": "siding", "closed": false, "points": [[0, 0], [0.5, 0.05]]}
  ],
  "trains": [{"id": "supply", "track": "ring", "at": [0.3, 0.1], "speed": 7.5,
    "cars": [{"vehicle": "engine"}, {"vehicle": "wagon"}, {"vehicle": "wagon", "turned": true}],
    "stops": [{"at": [0.4, 0.2], "wait": 20}, {"at": [0.2, 0.3], "wait": -1}]}]
}`

@(private = "file")
railway :: proc(t: ^testing.T) -> (r: tracks.Railway) {
	testing.expect(t, json.unmarshal(transmute([]byte)string(RAILWAY), &r) == nil)
	return
}

@(test)
railway_round_trips :: proc(t: ^testing.T) {
	r := railway(t)
	defer tracks.destroy(&r)
	ed: editor.Editor
	defer editor.destroy(&ed)
	h := header()
	h.railway = r
	l := build(&ed, nil, h)
	defer destroy(&l)
	text := encode(l)
	defer delete(text)
	back, warnings, err := decode(transmute([]byte)text)
	defer destroy(&back)
	testing.expect(t, err == .None && len(warnings) == 0)
	b := back.railway
	testing.expect(t, len(b.vehicles) == 2 && b.vehicles[0].mass == 90 && b.vehicles[1].path == "../models/wagon.glb")
	testing.expect(t, len(b.tracks) == 2 && b.tracks[0].closed && !b.tracks[1].closed && b.tracks[0].points[2] == {0.4, 0.3})
	tr := b.trains[0]
	testing.expect(t, tr.id == "supply" && tr.track == "ring" && tr.at == {0.3, 0.1} && tr.speed == 7.5)
	testing.expect(t, len(tr.cars) == 3 && !tr.cars[1].turned && tr.cars[2].turned && tr.cars[0].vehicle == "engine")
	testing.expect(t, len(tr.stops) == 2 && tr.stops[1] == {{0.2, 0.3}, -1})
	again := encode(back)
	defer delete(again)
	testing.expect(t, again == text)
	testing.expect_value(t, strings.count(text, "\n      { \"id\""), 5) // a line each

	// a point still being drawn is no track yet; without a railway no section
	append(&l.railway.tracks[0].points, [2]f32{1, 1})
	resize(&l.railway.tracks[1].points, 1)
	stub := encode(l)
	defer delete(stub)
	testing.expect(t, !strings.contains(stub, "siding"))
	h.railway = {}
	bare := build(&ed, nil, h)
	defer destroy(&bare)
	none := encode(bare)
	defer delete(none)
	testing.expect(t, !strings.contains(none, "railway"))
}

@(test)
a_railway_is_repaired :: proc(t: ^testing.T) {
	l, warnings, err := decode(transmute([]byte)string(`{"format": "sandtable-level", "version": 1, "worldScale": 1, "railway": {
	  "vehicles": [{"id": "a", "path": "a.glb"}, {"id": "a", "path": "b.glb"}],
	  "tracks": [{"id": "track_1", "closed": true, "points": [[0, 0], [9, 0]]}, {"id": "track_1", "points": [[0, 5], [9, 5]]}, {"points": [[0, 7], [9, 7]]}],
	  "trains": [{"id": "x", "track": "gone", "cars": [{"vehicle": "lost"}]}, {"id": "x", "track": "track_1"}]
	}}`))
	defer destroy(&l)
	testing.expect(t, err == .None)
	r := l.railway
	testing.expect(t, r.vehicles[0].id == "a" && r.vehicles[1].id == "vehicle_2")
	testing.expect(t, r.tracks[0].id == "track_1" && r.tracks[1].id == "track_2" && r.tracks[2].id == "track_3" && !r.tracks[0].closed)
	testing.expect(t, len(r.trains) == 2 && r.trains[1].id == "train_1" && r.trains[0].track == "gone", "kept, not dropped")
	testing.expectf(t, len(warnings) == 7, "%v", warnings)
}

@(test)
the_mission_gets_the_railway :: proc(t: ^testing.T) {
	r := railway(t)
	defer tracks.destroy(&r)
	s := f32(0.005)
	g := Game{origin = {0.05, 0}, size = {100, 80}}
	frame := gamemap.Frame{origin = {0.05, 0}, size = {100, 80}, yaw = 30, world_scale = s}
	base, _ := parse_mission(transmute([]byte)string(`{"trains": [{"id": "old"}], "vehicles": [], "notes": "kept"}`), context.temp_allocator)
	in_ := Export_Input{game = g, world_scale = s, base = base, map_path = "m.json", map_frame = frame, railway = r}
	out, stats := export_mission(in_, context.temp_allocator)
	testing.expectf(t, len(stats.replaced) == 2, "%v", stats.replaced)
	testing.expect(t, !strings.contains(out, "old") && strings.contains(out, "kept"))

	m: mission.Mission // the game's own
	testing.expect(t, json.unmarshal(transmute([]byte)out, &m, allocator = context.temp_allocator) == nil, out)
	testing.expect(t, len(m.vehicles) == 2 && m.vehicles[0].model == "../models/engine.glb" && m.vehicles[0].mass == 90)
	testing.expect(t, len(m.tracks) == 2 && m.tracks[0].closed && len(m.tracks[0].points) == 4 && m.tracks[0].points[0].h == nil)
	at := proc(frame: gamemap.Frame, p: [2]f32, x, y: f32) -> bool {
		q := gamemap.world_to_map(frame, {p.x, 0, p.y})
		return abs(q.x - x) < 1e-2 && abs(q.y - y) < 1e-2
	}
	p := m.tracks[0].points[1]
	testing.expectf(t, at(frame, {0.4, 0.1}, p.x, p.y), "%v", p)
	tr := m.trains[0]
	testing.expect(t, tr.track == "ring" && tr.speed == 7.5 && at(frame, {0.3, 0.1}, tr.x, tr.y))
	testing.expect(t, len(tr.cars) == 3 && tr.cars[2].turned && len(tr.stops) == 2 && tr.stops[1].wait == -1 && at(frame, {0.2, 0.3}, tr.stops[1].x, tr.stops[1].y))

	// a level without one leaves the base's alone
	in_.railway = {}
	out, stats = export_mission(in_, context.temp_allocator)
	testing.expect(t, len(stats.replaced) == 0 && strings.contains(out, "old"))
}
