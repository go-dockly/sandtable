# Setup

Set up Odin (at its pinned commit), wgpu-native and GLFW as [owgpu's README](https://github.com/go-dockly/owgpu#toolchain) says; osplat and commandos use the same. That includes Odin's `cgltf`, which reads the GLBs and does not come built:

```
sh "$(odin root)/vendor/cgltf/src/build_cgltf.sh"
```

## Checkouts

Side by side:

```
dev/
  owgpu/        the device, window, drawing & loading GLBs
  osplat/       loading, sorting & drawing splats
  models/       locomotive and wagons, for trains   (go-dockly/models)
  commandos/    the game: its map, its trains and its guards are built into sandtable
  ospz/         .spz loading, used by osplat   (algo-boyz/ospz)
  ozstd/        zstd, used by ospz             (algo-boyz/ozstd)
  sandtable/
```

## Build

```
odin build app -out:sandtable -o:speed -collection:cmd=../commandos
./sandtable --help
./sandtable --check       # does the GPU draw what it should?
```

The editor is the `app/` package; `-out:sandtable` because Odin names the program after its folder, and a program called `app` can't sit beside the `app/` folder. The collection says where commandos' `gamemap` is (the map's format, movement and sight, so the editor previews with the game's own code). owgpu and osplat are imported by path. `models/` is not needed to build.

`-define:WGPU_DEBUG=true` reports WebGPU's validation errors in full. Tests and CI: [development.md](development.md).
