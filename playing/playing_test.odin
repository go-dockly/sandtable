package playing

// odin test playing -collection:cmd=../commandos
//
// A flat map of 60 x 40 m at Krakow's scale, turned 30 degrees against the
// capture.

import "core:math/linalg"
import "core:strings"
import "core:testing"

import "cmd:game"
import "cmd:gamemap"

S :: f32(0.005)
DT :: f32(1.0 / 60)

@(private = "file")
ground :: proc(yaw := f32(30)) -> gamemap.Map {
	m := gamemap.make_map({origin = {0.3, -0.2}, size = {60, 40}, yaw = yaw, world_scale = S, ground = 0.1}, 1, 60, 40)
	for y in 0 ..< 40 do for x in 0 ..< 60 do gamemap.set_cell(&m, 0, x, y, 0, .Ground)
	ring := make([][2]f32, 4, context.temp_allocator)
	ring[0], ring[1], ring[2], ring[3] = {40, 10}, {50, 10}, {50, 20}, {40, 20}
	_ = gamemap.apply_edits(&m, []gamemap.Edit{{id = "house", kind = .Building, footprint = ring, height = 6}}, context.temp_allocator)
	return m
}

MISSION :: `{"title": "Test", "playerSpawn": {"x": 5.5, "y": 30.5}, "extraction": {"x": 30.5, "y": 30.5, "radius": 3},
	"objective": {"id": "plans", "type": "retrieve", "x": 15.5, "y": 30.5}`

@(private = "file")
go :: proc(s: ^Session, input: game.Input, seconds: f32) {
	for _ in 0 ..< int(seconds / DT + 0.5) do update(s, input, DT)
}

// Won, begun again, and gone without a trace; twice.
@(test)
a_mission_from_its_text :: proc(t: ^testing.T) {
	m := ground()
	defer gamemap.destroy(&m)
	s: Session
	for _ in 0 ..< 2 {
		testing.expect_value(t, start(&s, MISSION + "}", ".", &m), "")
		testing.expect(t, s.on && s.world.player.position == {5.5, 30.5})
		testing.expect(t, strings.has_prefix(goal(&s), "get the objective"))
		go(&s, {move = {1, 0}}, 0.8)
		go(&s, {}, 0.5)
		update(&s, {interact = true}, DT)
		testing.expect_value(t, goal(&s), "to the way out")
		go(&s, {move = {1, 0}}, 2)
		text, bad := news(&s)
		testing.expectf(t, strings.has_prefix(text, "DONE in ") && !bad && goal(&s) == "", "%q", text)
		took := s.seconds
		go(&s, {}, 1)
		testing.expect(t, took > 1 && s.seconds == took, "the clock stands once it is over")
		update(&s, {restart = true}, DT)
		testing.expect(t, s.world.player.position == {5.5, 30.5} && s.seconds == 0 && !s.world.objective_complete)
		stop(&s)
		testing.expect(t, !s.on && len(m.layers) > 0 && gamemap.standable(&m, {0, 5, 30}, {radius = 0.4}), "the editor's map is still there")
	}
}

@(test)
where_he_begins :: proc(t: ^testing.T) {
	m := ground()
	defer gamemap.destroy(&m)
	s: Session
	defer stop(&s)
	at := gamemap.map_to_world(m.frame, {20.5, 8.5, 0}).xz
	testing.expect_value(t, start(&s, MISSION + "}", ".", &m, at), "")
	testing.expect(t, linalg.length([2]f32{s.world.player.position.x - 20.5, s.world.player.position.y - 8.5}) < 0.01)
	go(&s, {move = {1, 0}}, 0.5)
	update(&s, {restart = true}, DT)
	testing.expect(t, abs(s.world.player.position.x - 20.5) < 0.01, "and there again")

	in_house, off := gamemap.map_to_world(m.frame, {45, 15, 0}).xz, gamemap.map_to_world(m.frame, {-5, 15, 0}).xz
	testing.expect_value(t, start(&s, MISSION + "}", ".", &m, in_house), "no room to stand there")
	testing.expect(t, !s.on)
	testing.expect_value(t, start(&s, MISSION + "}", ".", &m, off), "no room to stand there")
	testing.expect_value(t, start(&s, `{"playerSpawn": {"x": 45, "y": 15}}`, ".", &m), "the start has no room to stand")
}

@(test)
what_the_game_refuses :: proc(t: ^testing.T) {
	m := ground()
	defer gamemap.destroy(&m)
	s: Session
	testing.expect(t, strings.has_prefix(start(&s, `{"title": `, ".", &m), "not a mission"))
	why := start(&s, MISSION + `, "vehicles": [{"id": "engine", "model": "nowhere.glb"}]}`, "some/folder", &m)
	testing.expectf(t, strings.contains(why, "some/folder/nowhere.glb") && !s.on, "%q", why)
}

// The keys go the same way on the screen as in commandos, however the map lies
// in the world and the view is turned.
@(test)
keys_on_the_screen :: proc(t: ^testing.T) {
	on_screen :: proc(azimuth: f32, world: [2]f32) -> [2]f32 { // right, up
		s, c := linalg.sin(linalg.to_radians(azimuth)), linalg.cos(linalg.to_radians(azimuth))
		return {world.x * c - world.y * s, -world.x * s - world.y * c}
	}
	for yaw in ([]f32{0, 30, -70}) do for azimuth in ([]f32{45, 0, 135, 200}) {
		m := ground(yaw)
		defer gamemap.destroy(&m)
		for key in ([][2]f32{{0, -1}, {1, 0}, {-1, 1}}) {
			p := steer(m.frame, azimuth, key)
			way := (gamemap.map_to_world(m.frame, {p.x, p.y, 0}) - gamemap.map_to_world(m.frame, 0)).xz / S
			here, there := on_screen(azimuth, way), on_screen(GAME_AZIMUTH, key)
			testing.expectf(t, linalg.length(here - there) < 1e-3, "yaw %v, azimuth %v, key %v: %v, not %v", yaw, azimuth, key, here, there)
		}
	}
}

// A car's place on the map, by the matrix, is where the map says it is; and the
// light falls from where it did.
@(test)
map_to_world :: proc(t: ^testing.T) {
	m := ground()
	defer gamemap.destroy(&m)
	w := to_world(m.frame)
	for p in ([][3]f32{0, {12, 7, 3}, {60, 40, -1}}) {
		q := (w * [4]f32{p.x, p.z, p.y, 1}).xyz
		testing.expect(t, linalg.length(q - gamemap.map_to_world(m.frame, p)) < 1e-4)
	}
	sun := linalg.normalize([3]f32{-0.45, -0.8, -0.4})
	d := to_map_dir(m.frame, sun)
	back := linalg.normalize((w * [4]f32{d.x, d.y, d.z, 0}).xyz)
	testing.expectf(t, linalg.length(back - sun) < 1e-3, "%v, not %v", back, sun)
}

// A long frame does not carry him through a wall, and the clock stands when it
// is over.
@(test)
long_frames :: proc(t: ^testing.T) {
	m := ground()
	defer gamemap.destroy(&m)
	s: Session
	defer stop(&s)
	at := gamemap.map_to_world(m.frame, {36.5, 15.5, 0}).xz
	testing.expect_value(t, start(&s, `{"playerSpawn": {"x": 1, "y": 1}}`, ".", &m, at), "")
	for _ in 0 ..< 20 do update(&s, {move = {1, 0}, run = true}, 1)
	testing.expectf(t, s.world.player.position.x < 40, "through it: %v", s.world.player.position)
	testing.expectf(t, abs(s.seconds - 20 * FRAME_MAX) < 1e-3, "%v", s.seconds)
	testing.expect_value(t, goal(&s), "no way out yet: this cannot be won")
}
