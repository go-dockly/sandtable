# Exporting a level to Commandos

**What it does:**
- **`ctrl+E`** (`cmd+E` on a Mac) writes the level's `build/`: the gameplay map (`map.json` and `map.bin`) and `mission.json`, which names it in `"map"`. commandos loads the mission unchanged with its own `mission.load`.
- **The game plays every mission on its map.** commandos refuses a mission without one; there is no 2D fallback any more. So a level with no capture, and so no terrain to build a map from, does not export: the editor says so and writes nothing.
- **Everything solid is in the map, at its real height.** Krakow's buildings, walls and trees, low walls and hedges, and the placed cars (as props) are map features, stamped into the map's cells and sight spans. The game draws them as tall as they are, and blocks movement and sight with the same data.
- **The gameplay** put there in the editor (`2`) is written as `playerSpawn`, `objective`, `extraction` and `guards`, in map metres. What the level has not is taken from `levels/krakow/mission.base.json`, and so is everything else in that file; the export never changes it, so you can re-export any time. Without a start in either the player begins on open ground of the map, near its middle.
- **Tracks and trains** drawn in the editor (`1`) are written as `vehicles`, `tracks` and `trains`, in place of the base's. A train the game would refuse is left out and named, so the mission still loads.
- **2D keys are dropped.** The game no longer reads `coordinateSpace`, `buildings`, `walls` or `cover`. If the base file has them, the export leaves them out and says which; make them map edits (`Volume`, `Building`) instead.
- **`props`** lists every car with its model, position, height, yaw and size, for drawing the GLBs in the game later. Their solids are already in the map.
- **Map metres.** Positions are metres in the map's frame, the region turned by the map's yaw. The game region and the yaw are saved in the level, so adding a car later doesn't shift anything. By default the region is the whole terrain; edit `origin` and `size` under `game` in the level to cut out a smaller map.
- **The HUD shows the cursor in map metres**, so you can read off places for map edits.

**To play it** (commandos takes the mission as its argument):

```
cd ../commandos
./commandos ../sandtable/levels/krakow/build/mission.json
```

**How it is tested:**
- **Unit tests:** `odin test scene -collection:cmd=../commandos`, 23 pass. For the export they cover:
  - The merge with a base mission keeps the gameplay, other keys and integers, names the map, and drops and reports the 2D keys.
  - Without a base, the spawn lands on open ground of a map built from the test town.
  - Saving the region in the level round-trips, and an older level with `buildingsFromTerrain` still loads.
- **Against the game itself:** `odin run tools/commandos_check -collection:cmd=../commandos -collection:st=.` runs 53 checks, all passing. It builds a town's map with a building, a low wall and a car turned 30°, exports the mission as `ctrl+E` does, then uses commandos' own code to:
  - load the mission and its map with `mission.load`
  - check that the building, the car's centre and its nose, and the low wall block, and the street beside the car is open
  - find a route with the game's A* from spawn to extraction around the building, 62 m against 49 m in a straight line
  - run a railway drawn with the editor's code on a turned map: the same curve, and the train halts at its stop at the same moment as in the editor
  - play a mission put together with the editor's code on a turned map: everybody stands and looks where he was put, and the guard walks the way the editor drew
  - play the gameplay-map slice: sight over a low wall but not someone crouching behind it, and a ladder onto a roof

**Things to know:**
- The game's A* slows down on a region much over 200 × 200 m. The export warns you.
- The first export records the region and the map's yaw in the level; save the level (`ctrl+S`) to keep them.
