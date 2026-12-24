# Playing in the editor

`3` plays the level as it stands: unsaved changes and all, on the capture, in the level's look. `Esc` (or `3`) gives the editor back exactly as it was, the view too.

![Hidden in a wagon, played in the editor](playing.png)

It is not a copy of the game. The mission `ctrl+E` would write is put together, but not written, and commandos' own code reads and runs it: walking, sight, noise, guards, trains, the wagon, winning and losing. What happens here happens there.

## Keys

| Input | Does |
|-------|------|
| `3` | play from the start. In the panel: *Play it here* |
| `shift+3` | play from where the mouse is |
| `Esc`, `3` | back to the editor |
| `W` `A` `S` `D` | walk, on the screen the way they go in commandos (`W`: up and to the right), however the view is turned |
| `ctrl`, `shift` | sneak, run |
| `E` | interact: the objective, a ladder, a wagon |
| `R` | from the beginning, or from where `shift+3` began |
| `V` | show what the guards see |
| `F` | the view stays where it is / goes with him |
| drag, `←` `→`, scroll | turn the view, zoom |

All other keys do nothing while it runs, also `ctrl+S` and `ctrl+E`: `ctrl` is for sneaking. The panels are hidden. The time stops when it is won or lost.

He is blue, with a small mark above him that shows through houses. A calm guard is light red, a suspicious one orange, one who is after him deep red. In a wagon the mark is over its roof.

## Worth knowing

- **No start yet:** it begins on open ground in the middle, as the export has it.
- **`cannot play: ...`** says why. Mostly the start, or the mouse, is inside a house or off the map. A train the game would refuse is left out, as on the export, and the line says so.
- **He walks through a house, or stops at nothing:** the capture is only a picture, he walks on the gameplay map. `Tab` until *Map*, then `3`: now you see what he bumps into. [Map edits](workflow.md#3-the-gameplay-map) put it right.
- What `V` shows does not know the trains: one that stands in between hides him all the same.

## The code

`playing/` is the session without a window: `odin test playing -collection:cmd=../commandos`. `app/playing.odin` has the keys, the view and the drawing, and `level_mission` in `app/level.odin` puts the mission together, for the export and for this.
