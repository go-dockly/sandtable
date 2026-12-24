#!/usr/bin/env bash
# The whole way through the app, without anyone at the window: a made-up
# capture opened, a car stood in it, every view drawn, the level saved, opened
# again and exported, and the export played by commandos. Each step prints
# PASS or FAIL with what it measured; the exit code is the number that failed.
#
#   testdata/run.sh [./sandtable] [WORKDIR]
#
# Needs owgpu, osplat and commandos checked out beside sandtable, odin on PATH (for
# osplat's tools/synth and for commandos), python3 with numpy and Pillow,
# and a GPU or lavapipe with a display (Xvfb). The limits are well inside what
# the fixtures give and well outside what a break gives: each one was seen to
# fail with the code it guards broken on purpose.
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
beside=$(cd "$here/../.." && pwd)
bin=$(realpath "${1:-./sandtable}")
work=${2:-$(mktemp -d)}
mkdir -p "$work" && work=$(cd "$work" && pwd)
failed=0

pass() { echo "PASS  $1"; }
fail() { echo "FAIL  $1"; failed=$((failed + 1)); }
# ok NAME COMMAND...: it exits 0; its output is in LOG
log=$work/log
ok() {
	local name=$1
	shift
	if "$@" >"$log" 2>&1; then pass "$name"; else fail "$name (exit $?)"; tail -15 "$log"; fi
}
# exits NAME CODE COMMAND...
exits() {
	local name=$1 want=$2
	shift 2
	"$@" >"$log" 2>&1
	local got=$?
	if [ $got = "$want" ]; then pass "$name"; else fail "$name: exit $got, not $want"; tail -5 "$log"; fi
}
# looks NAME CONDITION PICTURE [PICTURE]: python over a, b (floats 0..1, h x w
# x 3) and share(mask), the part of the picture where it holds
looks() {
	local name=$1 cond=$2
	shift 2
	python3 - "$name" "$cond" "$@" <<-'P' || failed=$((failed + 1))
		import sys
		import numpy as np
		from PIL import Image
		name, cond, files = sys.argv[1], sys.argv[2], sys.argv[3:]
		try:
		    v = [np.asarray(Image.open(f).convert("RGB")) / 255.0 for f in files]
		except OSError as e:
		    print("FAIL ", name, e); sys.exit(1)
		a, b = v[0], v[-1]
		r, g, bl = a[..., 0], a[..., 1], a[..., 2]
		share = lambda m: float(np.mean(m))
		got = eval(cond)
		print("PASS " if got else "FAIL ", name)
		sys.exit(0 if got else 1)
	P
}

cd "$work" || exit 1
rm -rf levels ./*.png bench.json
ok "the GPU's passes against their references (--check)" "$bin" --check
ok "a capture of 60,000 splats" odin run "$beside/osplat/tools/synth" -out:"$work/synth" -- town.ply 60000
ok "a car" python3 "$beside/owgpu/testdata/car_glb.py" car.glb

# F1 hides the panels, Escape lets go of the car
open=("$bin" town.ply --model car.glb --pos 0,0,8 --yaw 30)
shot() {
	local name=$1 keys=$2
	ok "picture: $name" "${open[@]}" --press "F1,ESCAPE$keys" --shot "$name.png"
}
shot game ""
shot soft ",X"
shot free ",C"
shot box ",TAB"
shot both ",TAB,TAB"
shot map ",TAB,TAB,TAB"
shot commandos ",P"
shot plain ",V"
ok "picture: panels" "${open[@]}" --shot panels.png

lawn="share((g > 1.3 * r) & (g > 1.3 * bl))" # game 0.126, both 0.088, map 0.021, box 0
drawn="share(a.max(2) > 0.2)"                # between 0.14 and 0.18, free 0.085
apart="share(np.abs(a - b).max(2) > 0.1)"
looks "the lawn, an eighth of the window" "0.1 < $lawn < 0.15 and 0.12 < $drawn < 0.17" game.png
looks "soft splats are another picture" "0.05 < share(np.abs(a - b).max(2) > 0.02) < 0.2 and $apart < 0.03" game.png soft.png
looks "the free camera, from farther" "0.04 < $lawn < 0.1 and $apart > 0.05" free.png game.png
looks "the grey-box has no lawn" "$lawn < 0.01 and $drawn > 0.13" box.png
looks "grey-box and splats together" "0.05 < $lawn < 0.12 and $drawn > 0.13" both.png
looks "the map" "$lawn < 0.05 and $apart > 0.1 and $drawn > 0.1" map.png game.png
looks "Commandos' palette is duller" "np.ptp(a, axis=2).mean() < 0.8 * np.ptp(b, axis=2).mean()" commandos.png game.png
looks "the car: a small red thing" "0.0005 < $apart < 0.004 and (lambda c: c[0] > 1.2 * c[2])(a[np.abs(a - b).max(2) > 0.1].mean(0))" game.png plain.png
looks "the panels, left and right" "share(np.abs(a - b)[:, :300].max(2) > 0.02) > 0.5 and share(np.abs(a - b)[:, -300:].max(2) > 0.02) > 0.3" panels.png game.png

ok "saved and exported" "${open[@]}" --press "F1,ESCAPE,ctrl+E,ctrl+S" --shot saved.png
for f in level.json build/map.json build/map.bin build/mission.json build/terrain.ground.pgm; do
	if [ -s "levels/town/$f" ]; then pass "wrote $f"; else fail "wrote $f"; fi
done
ok "opened again" "$bin" levels/town/level.json --press "F1,ESCAPE" --shot again.png
looks "and the same, over the message line" "share(np.abs(a - b)[:650].max(2) > 0.02) < 0.001" again.png game.png
# freed memory overwritten, as macOS does: the level must not keep any of it
cp levels/town/level.json once.json
ok "exported and saved a second time" env MALLOC_PERTURB_=85 "$bin" levels/town/level.json --press "ctrl+E,ctrl+S" --shot twice.png
ok "and the level is unchanged" cmp levels/town/level.json once.json
ok "the speed test" "$bin" levels/town/level.json --bench 5
ok "its five phases, half the splats in one" python3 -c "
import json
p = json.load(open('bench.json'))['phases']
assert len(p) == 5 and all(x['frames'] > 0 for x in p)
assert abs(p[2]['splatsDrawn'] / p[0]['splatsDrawn'] - 0.5) < 0.1, p[2]['splatsDrawn']
assert p[0]['sorts'] == 0 and p[4]['sorts'] > 0, [x['sorts'] for x in p]"

ok "commandos builds" odin build "$beside/commandos" -out:"$work/commandos" -o:speed
ok "commandos plays the export" ./commandos levels/town/build/mission.json --shot played.png
looks "its floor and its solids" "share(np.abs(a - np.array([150, 152, 140]) / 255).max(2) < 0.02) > 0.1 and share(np.abs(a - np.array([150, 110, 80]) / 255).max(2) < 0.02) > 0.001" played.png

# a railway round the lawn, on commandos' test vehicle, and a train that is too
# long for its siding: that one stays out of the mission, which the game would
# refuse with it
mkdir -p levels/rail
python3 - "$beside/commandos/testmap/vehicle.gltf" <<-'P'
	import json, sys
	level = json.load(open("levels/town/level.json"))
	level["railway"] = {
	    "vehicles": [{"id": "wagon", "path": sys.argv[1]}],
	    "tracks": [{"id": "ring", "closed": True, "points": [[-15, -15], [15, -15], [15, 15], [-15, 15]]},
	               {"id": "siding", "points": [[-18, 18], [-8, 18]]}],
	    "trains": [{"id": "round", "track": "ring", "at": [10, 15], "speed": 8, "cars": [{"vehicle": "wagon"}] * 2,
	                "stops": [{"at": [-15, 0], "wait": 5}]},
	               {"id": "long", "track": "siding", "at": [-8, 18], "speed": 8, "cars": [{"vehicle": "wagon"}] * 2}],
	}
	json.dump(level, open("levels/rail/level.json", "w"))
P
rail=("$bin" levels/rail/level.json)
ok "picture: a railway" "${rail[@]}" --press "F1" --shot rail.png
ok "picture: its editor" "${rail[@]}" --press "F1,ONE" --shot rail_edit.png
looks "rails and a train" "0.01 < $apart < 0.08" rail.png again.png
looks "points and lines while it is edited" "0.002 < $apart < 0.05" rail_edit.png rail.png
ok "a railway saved and exported" "${rail[@]}" --press "ctrl+E,ctrl+S" --shot no.png
ok "and the mission has it, without the train that cannot run" python3 -c "
import json
m = json.load(open('levels/rail/build/mission.json'))
assert [t['id'] for t in m['trains']] == ['round'], m['trains']
assert [t['id'] for t in m['tracks']] == ['ring', 'siding'] and len(m['tracks'][0]['points']) == 4
r = json.load(open('levels/rail/level.json'))['railway']
assert [t['id'] for t in r['trains']] == ['round', 'long'], r['trains']"
# the ring keeps clear of everything; a line through the house and the car does not
says() { # NAME TEXT: in the last output
	if grep -q -- "$2" "$log"; then pass "$1"; else fail "$1"; tail -5 "$log"; fi
}
python3 - <<-'P'
	import json, os
	level = json.load(open("levels/rail/level.json"))
	level["railway"]["tracks"] = [{"id": "line", "points": [[-18, 0], [0, 0], [0, 18]]}]
	level["railway"]["trains"] = []
	os.makedirs("levels/blocked", exist_ok=True)
	json.dump(level, open("levels/blocked/level.json", "w"))
P
ok "a ring round the house exported" "${rail[@]}" --press "ctrl+E" --shot no.png
if grep -q "tracks run through" "$log"; then fail "with nothing in its way"; else pass "with nothing in its way"; fi
ok "a line through the house exported" "$bin" levels/blocked/level.json --press "ctrl+E" --shot no.png
says "with a warning" "tracks run through"
ok "picture: what is in its way" "$bin" levels/blocked/level.json --press "F1,ONE" --shot blocked.png
looks "in red" "0.0005 < share((r > 0.9) & (abs(g - 70 / 255) < 0.05) & (abs(bl - 60 / 255) < 0.05)) < 0.02" blocked.png
ok "commandos plays the railway" ./commandos levels/rail/build/mission.json --shot rail_played.png

# the start, the way out and three guards, one of them in the house: the check
# names him, the export passes everything on
python3 - <<-'P'
	import json, os
	level = json.load(open("levels/town/level.json"))
	guard = lambda i, facing, *patrol: {"id": i, "speed": 3, "pause": 1, "facing": facing, "patrol": patrol}
	level["gameplay"] = {
	    "spawn": [-18, 0], "objective": {"id": "plans", "type": "retrieve", "at": [12, 4]}, "extraction": {"at": [0, 18], "radius": 3},
	    "guards": [guard("round", 0, [12, -12], [12, 12]), guard("post", 90, [0, -14]), guard("inside", 0, [0, 0])],
	}
	os.makedirs("levels/play", exist_ok=True)
	json.dump(level, open("levels/play/level.json", "w"))
P
play=("$bin" levels/play/level.json)
ok "picture: people" "${play[@]}" --press "F1" --shot play.png
ok "picture: their editor" "${play[@]}" --press "F1,TWO" --shot play_edit.png
ok "picture: they walk" "${play[@]}" --press "F1,TWO,SPACE" --shot play_walk.png
looks "guards and a box, over the message line" "0.0002 < share(np.abs(a - b)[:650].max(2) > 0.1) < 0.01" play.png again.png
looks "names, ways and the way out while they are edited" "0.001 < $apart < 0.05" play_edit.png play.png
looks "and what they see while they walk" "0.0005 < $apart < 0.05" play_walk.png play_edit.png
ok "a mission saved and exported" "${play[@]}" --press "ctrl+E,ctrl+S" --shot no.png
says "with a word about the guard in the house" "1 thing in the gameplay cannot work"
ok "and everything is in it" python3 -c "
import json
m = json.load(open('levels/play/build/mission.json'))
l = json.load(open('levels/play/level.json'))
assert [g['id'] for g in m['guards']] == [g['id'] for g in l['gameplay']['guards']] == ['round', 'post', 'inside']
assert m['objective']['id'] == 'plans' and m['extraction']['radius'] == 3 and len(m['guards'][0]['patrol']) == 2
turned = (90 - l['map']['yaw']) % 360
assert abs(m['guards'][1]['facing'] - turned) < 0.2, (m['guards'][1], l['map']['yaw'])"
ok "commandos plays it" ./commandos levels/play/build/mission.json --shot play_played.png

# the same level played in the editor: on a copy without a build/, to see that
# nothing is written; ctrl+E, ctrl+S and the editor's keys are the game's while
# it runs, and Escape gives the editor back as it was
mkdir -p levels/here && cp levels/play/level.json levels/here/level.json && cp levels/here/level.json here.json
here=("$bin" levels/here/level.json)
steps=$(printf 'D,%.0s' {1..25})
ok "picture: the editor before" "${here[@]}" --press "F1" --shot here_before.png
ok "picture: played" "${here[@]}" --press "F1,THREE" --shot here.png
ok "picture: some steps on" "${here[@]}" --press "F1,THREE,${steps%,}" --shot here_on.png
ok "played, every key pressed, and back" "${here[@]}" --press "F1,THREE,D,D,ctrl+E,ctrl+S,DELETE,TAB,C,Q,P,ONE,TWO,A,V,F,${steps}ESCAPE" --shot here_after.png
looks "he is there, blue on any palette" "0.0001 < share((abs(r - 70 / 255) < 0.02) & (abs(g - 150 / 255) < 0.02) & (bl > 0.98)) < 0.01" here.png
looks "he walks, and the view with him" "$apart > 0.05" here_on.png here.png
looks "and the editor is as it was" "share(np.abs(a - b)[:650].max(2) > 0.02) < 0.0001" here_after.png here_before.png
ok "nothing was written" cmp levels/here/level.json here.json
if [ -e levels/here/build ]; then fail "and nothing exported"; else pass "and nothing exported"; fi
python3 - <<-'P'
	import json
	level = json.load(open("levels/here/level.json"))
	level["gameplay"]["spawn"] = [0, 8]
	json.dump(level, open("levels/here/level.json", "w"))
P
ok "a start inside the car" "${here[@]}" --press "F1,THREE" --shot no.png
says "is not played" "cannot play: the start has no room to stand"

exits "a capture that is not there: exit 1" 1 "$bin" nowhere.ply --shot no.png
exits "a level that is not there: exit 1" 1 "$bin" nowhere.json
exits "an unknown flag: exit 2" 2 "$bin" --nonsense 1

echo
if [ $failed = 0 ]; then echo "all passed"; else echo "$failed failed (in $work)"; fi
exit $failed
