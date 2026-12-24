# Development

The way of working is osplat's ([its docs/development.md](https://github.com/go-dockly/osplat/blob/main/docs/development.md)): everything vetted, every shader held against a reference on the CPU, and a check only counts once it was seen to fail with its code broken on purpose.

## Build, vet, test

```
C="-collection:cmd=../commandos"
odin build app -out:sandtable -o:speed $C
odin check app -vet -vet-packages:main,editor,scene,mapgen,terrain,artgrid,pixelart,tracks,gameplay,playing,gamemap,raildraw $C
./sandtable --check                  # the shaders, on this GPU
testdata/run.sh ./sandtable          # the whole way on a made-up capture (needs numpy, Pillow)
```

### The packages' tests, without a GPU

```
odin test terrain     # 10: a synthetic street with a slope, a building with no ground under it, a tree, a car, haze, sky blobs, at Krakow's scale too; export and load_export round trip
odin test editor      # 16: rays through both cameras, picking, cursor on street and roof, modes, ids, undo / redo, settling
odin test pixelart    # 7: the look's rules on small scenes: the vote, coverage, outlines, haze, palettes; even art pixels
odin test artgrid     # 5: snapped render + shifted picture land every point where the true view does, the picture covers the window, the grid stays on the world, zoom resizes in buckets
odin test tracks -collection:cmd=../commandos   # 13: drawing, rings, moving and inserting points, trains and stops kept on their track, undo / redo, running, what the game refuses, heights, what is in a track's way
odin test gameplay -collection:cmd=../commandos # 7: rounds, moving, turning, one of each, undo / redo, what cannot work, ways and roofs, sight, guards walking
odin test playing -collection:cmd=../commandos  # 6: a mission from its text, won and begun again, beginning anywhere, what the game refuses, keys on the screen, between map and world, long frames
odin test scene -collection:cmd=../commandos    # 23: level round trip, the railway and the gameplay in the level and the mission, repairs, paths, the map section, the pixel section and its interpolation, the level list, the export's merge, its map and dropped 2D keys, a spawn on the map's open ground
odin test mapgen -collection:cmd=../commandos   # 9: a turned synthetic town at Krakow's scale: alignment, buildings, a courtyard, a tree, walls high and low, edits, ids, at 1 and 0.5 m
(cd ../commandos && odin test gamemap)         # 14: movement, ledges, ladders and roofs, links and abilities, sight by stance, cones, edits, files, speed
odin run tools/commandos_check -collection:cmd=../commandos -collection:st=.   # 53 checks in the game's own code
```

## Checks

`--check` draws with the GPU and compares with what should come out; one line a check, every detail when one fails or with `--verbose`; it exits 1 if any failed.

| Check | Compares |
|---|---|
| `post` | the pixel-art pass with `pixelart/reference.odin`: noise that reaches every branch, in all 64 combinations of its settings |
| `upscale` | the art over a window with the same file's `upscaled`, at whole and broken scales |
| `depth` | splats before and behind a solid board: soft and crisp, in both cameras |
| `sorting` | splats only moved since the last sort with splats sorted anew; that a still camera does no work and a turn sorts |

The projection, the sort and the splats' own maths are osplat's, checked by `osplat --check`.

`testdata/run.sh` opens a made-up town (osplat's `tools/synth`) with a made-up car (owgpu's `testdata/car_glb.py`), draws every view with `--shot`, saves, opens again, exports, runs the speed test and has commandos play the export; then the same with a railway, with one through the house, and with guards; and plays that last one in the editor. To see a view of your own the same way: `./sandtable LEVEL --shot out.png --press TAB,TAB,TAB`.

## CI

Every push to `main` and every pull request ([.github/workflows/ci.yml](../.github/workflows/ci.yml)), on Linux with lavapipe under Xvfb: build, vet and the tests above; then `testdata/run.sh`. The toolchain is owgpu's action (`owgpu/.github/actions/setup`); owgpu, osplat and commandos are taken at their `main`.

## Layout

As in osplat, each folder is one Odin package. What can be tested without a window is a package of its own; the rest is the app.

| Package | Holds | Tests |
|---------|-------|-------|
| `terrain/` | the terrain proxy: heightmaps from the cloud, height / normal / footprint sampling, ray picking, heightmap export | `odin test terrain` |
| `editor/` | objects with stable ids, the select / place / move state machine, undo / redo, cursor rays, picking, click-or-drag, terrain snapping | `odin test editor` |
| `tracks/` | tracks, trains and stops: drawing, moving, undo / redo, running them with commandos' `rail/`, and what is in their way on the map | `odin test tracks -collection:cmd=../commandos` |
| `gameplay/` | the start, the objective, the way out and the guards: putting, moving, undo / redo, and what the game's code says to them on the map | `odin test gameplay -collection:cmd=../commandos` |
| `playing/` | a level's mission played in the editor: commandos' `game/` on the text the export would write, and the way between its map and the capture | `odin test playing -collection:cmd=../commandos` |
| `scene/` | the level file (read, write, repair, asset references, relative paths, the map section and its edits, the pixel section, the railway, the gameplay) and the Commandos export | `odin test scene -collection:cmd=../commandos` |
| `artgrid/` | the game camera's art grid: a fixed density, the zoom as a fractional scale, the camera snapped to the grid and the remainder shifted on screen, target sizes in buckets | `odin test artgrid` |
| `pixelart/` | the look: the pixel-art pass and the fractional upscale as shaders, both again on the CPU to hold them against (`reference.odin`), and the palettes | `odin test pixelart` |
| `mapgen/` | the automatic gameplay map from the terrain proxy: alignment, structures to buildings, trees and walls, props, ground; feature ids and retargeting edits | `odin test mapgen -collection:cmd=../commandos` |
| `../owgpu/` | `gpu/` (the device), `window/` (window, input, frames), `draw/` (meshes, shapes, lines, panels, text), `glb/` (GLB / glTF files as triangles, base colours and images) | its own |
| `../osplat/` | `render/` (splats: project, sort, draw), `cpu/` (cameras, loading `.ply`), `spz/`, `check/` | [its own](https://github.com/go-dockly/osplat/blob/main/docs/development.md) |
| `../commandos/gamemap/` | the gameplay map itself, shared with the game: format, layered A*, sight, edits | `cd ../commandos && odin test gamemap` |
| `tools/mapgen_check/` | the gameplay map from a terrain export alone: diagnostics, map files, a picture | `odin run tools/mapgen_check -collection:cmd=../commandos -collection:st=. -- levels/x/build/terrain.terrain.json [levels/x/level.json]` |
| `tools/commandos_check/` | a town, its map and mission exported as ctrl+E does, through commandos' own loader, collision and A*; and the gameplay map end to end: mapgen, edits, the map files, a mission in map metres, played by commandos | `odin run tools/commandos_check -collection:cmd=../commandos -collection:st=.` |

| App file (`app/`) | Does | From |
|----------|------|------|
| `main.odin` | input, the frame: splats and objects into one target, then the pixel-art pass, then outlines and panels | pass order from `pixlsplat/src/main.odin` |
| `placement.odin` | loaded models, mouse and keyboard editing, drawing, overlay, command line | |
| `level.odin` | open, save, reload, autosave, missing models, export | |
| `playing.odin` | playing the level: keys, the view, drawing | `commandos/main.odin`, `commandos/render/` |
| `terrain_view.odin` | terrain build at load, grey-box | |
| `ui.odin` | microui on owgpu's canvas: input in, commands out; shortcuts buttons can press | `odins-raylib/2D/gui/microui/rlmu` |
| `panels.odin` | the panels | |
| `map_view.odin` | the gameplay map: build, map view, the guard's cone, map export | |
| `model.odin` | GLBs as meshes in the scene pass, lit by one sun | pivot, palette & lighting lessons from pixlsplat |
| `splat.odin` | the capture through osplat, and when its splats are sorted | `ospz/viewer/main.odin` |
| `cameras.odin` | isometric game camera scaled to the cloud; free orbit | `commandos/camera/isometric.odin`, the ospz viewer |
| `targets.odin` | the art pixel's size: the level's two ends, tuning | `pixlsplat/src/view.odin` |
| `draw.odin` | the passes and their targets | |
| `checks.odin` | `--check` | osplat's `checks.odin` |
