# 3D rendering — GPU only

All 3D tiles render through **Flutter GPU** via `flutter_scene` (Impeller).
There is no CPU fallback.

## Tiles

| Tile | View | Notes |
|---|---|---|
| 3D Rocket | `RocketGpuView` | airframe + parachute uploaded per nose-cone/parachute config; pinch/wheel zoom |
| Flight path | `FlightGpuView` (no terrain) | GPU grid + trail + drop line + airframe; labels and compass ride the overlay |
| 3D Flight | `FlightGpuView` + `SatelliteTerrain` | imagery atlas + DEM relief + 3D blob shadow |
| Onboard camera | `FlightGpuView` + `OnboardLens` | airframe hidden, glass vignette |

Geometry/stream builders live in `lib/ui/tiles/shared/gpu/`:

* `rocket_gpu_data.dart` — airframe and parachute conversion to GPU vertex
  streams with sRGB-to-linear albedo colors
  (`RocketMesh`/`ParachuteMesh`). Engine-free →
  `test/rocket_gpu_data_test.dart`.
* `terrain_gpu_data.dart` — retained `TerrainMesh` conversion into normalized
  UVs, baked hillshade RGB, radial feather alpha, plus the combined atlas
  mesh builder (`buildTerrainAtlasGpuData`). Engine-free →
  `test/terrain_gpu_data_test.dart`.
* `rocket_gpu_view.dart` — attitude node with mirror-composed transform;
  compass drawn as a 2D overlay through the standard view of the unmirrored
  camera.
* `flight_gpu_view.dart` — owns a `Scene` (procedural `GradientSkySource`
  skybox + directional sun matching the sky), drapes the terrain tiers
  (`UnlitMaterial`), draws the grid, GPS trail, drop line and 3D blob shadow
  on the ground (`LineSegmentsGeometry` and a flat disc mesh) and
  the CG-anchored airframe (`PhysicallyBasedMaterial`). World-space markers and
  HUD text ride the 2D overlay.

Camera/lens math is shared with the scene builder: `OrbitLens` / `OnboardLens`
(`flight_3d_common.dart`) compute the frame's `FlightCamera`, which is used both
for the engine camera and the overlay.

## Camera handedness

`flutter_scene` constructs its look-at basis as `right = up × forward`
(camera looking down +Z), whereas standard OpenGL camera projection uses
`right = up × backward` (camera looking down −Z). The views reconcile the two
by placing mesh content under a mirroring root node (`scale(-1, 1, 1)`) and
mirroring the engine camera through the same plane. The engine encoder
compensates the winding of mirrored subtrees, producing an unmirrored image
that aligns with the 2D overlay.

* Camera-facing ribbon geometries (the `LineSegmentsGeometry` family: grid,
  GPS trail, drop line) sit outside the mirror node to preserve ribbon
  facing. Their positions negate X at build time to align with the mirrored
  camera.
* The drape top side is wound to pass backface culling in
  `buildTerrainGpuData`.
* Single-sheet surfaces (`RocketMeshTri.noCull`, the parachute) emit mirrored
  twins in `buildParachuteGpuData` so they render from both sides. Shroud lines
  use crossed ribbons (tangent + radial) to remain visible from all angles.
* The parachute node translates to the popped tube mouth (transformed with the
  airframe's CG-anchored orientation) and scales at 1.5× relative to the
  airframe without applying body rotation, remaining upright at all attitudes.

Line ribbons carry world-space width scaled with the camera distance
(`_lineWidthBucket`, ~1.5–2 screen pixels, quantized to powers of 1.5). The
grid keys its width to the ground distance under the target. Trail and drop
lines write and test depth against the scene with a small `depthBias` so
ground-clamped lines remain visible over the terrain surface.

## Terrain loading and resources

Terrain processing runs off the UI thread and is cached per launch site:

* Imagery/DEM fetches have bounded caches per site in `satellite_ground.dart`.
  Incomplete coverage is retried with backoff, and changing sites clears the
  displayed DEM/imagery before resolving the scene.
* Retained `TerrainMeshSet` instances build on a background isolate via
  `cachedTerrainMeshes` (`compute(buildTerrainMeshesSpec, spec)`). While a job
  runs, tiles show the ground grid with a "Loading imagery…" overlay.
* The GPU drape (combined tier mesh + single atlas `Texture2D`) is cached per
  `SatelliteTerrain` in `flight_gpu_view.dart`. Atlas rasterization runs on the
  engine's raster thread. GPU vertex conversion runs through `compute`;
  context-only atlases are capped at 2 megapixels. Detailed atlases preserve
  native pad imagery beside a downsampled column of outer/mid imagery, capped
  at 8 megapixels / 4096 pixels per dimension. Uploads run one at a time
  without a mip chain. Native engine upload latency still
  requires on-device profiling.
* In replay mode, scene extents (`maxAlt`/`maxHoriz`) and camera framing
  follow the played flight history, while `gridMaxAlt`/`gridMaxHoriz` hold the
  full recording's bounds so the ground grid maintains its complete size from
  the start.

Replay display smoothing is enabled by default. Display frames interpolate
the pose and trail tip while the recorded trail prefix, its terrain heights,
and its GPU strip are retained between fixes at the same line width. A theme
change replaces the gradient skybox. The two flight-path tiles reverse the
horizontal drag before passing it to the shared orbit controller.

The 3D framebuffer uses native display resolution and the renderer’s default
anti-aliasing. Camera-only updates reuse trail tip and drop line geometry
while their endpoints and width buckets stay fixed.

## Rendering paths

1. **flutter_scene (Flutter GPU)** renders all 3D scene elements: the PBR
   airframe, the unlit textured terrain drape, camera-facing ribbon lines
   (grid, GPS trail, drop line), the ground blob shadow (opaque flat disc,
   order-independent against the translucent drape), and the gradient skybox.
   Directional sunlight matches the terrain hillshade direction with
   intensity 1.8.
2. **2D `CustomPaint` overlay** clipped to the view bounds renders
   annotations through the shared `FlightCamera`: launch site flag, ground
   N/E labels, dead-reckoning connector/ring, under-ground badge, compass,
   vignette, and imagery attribution.
3. **flutter_map** renders the 2D map tile and satellite layer, sharing the
   tile disk cache with the 3D drape.

## Terrain details

* Tiers: outer 20×20 km, mid 10×10 km, pad 2.5×2.5 km. The GPU drape combines
  retained `TerrainMesh` tiers into a single mesh sampling a compact atlas
  texture (`buildTerrainAtlasGpuData`). Rasterization and GPU UV conversion
  share `terrainAtlasLayout`; pad pixels retain native resolution while distant
  imagery uses the smaller context budget. Tier draw order is sequential
  (outer, mid, pad).
* Per-vertex alpha applies a radial feather (`satRimAlpha`), opaque inside
  `satFeatherStart` of the tier radius and fading to zero at the imagery's
  boundary.
* Tiers share the ground DEM elevation without vertical offsets.
* Terrain material uses `UnlitMaterial` with `AlphaMode.blend`.
* Hillshade is baked per vertex from the fixed sun direction in
  `terrainAtlasInBackground`. Temporary image codecs and pictures are disposed.

## Build requirements

* `windows/runner/main.cpp` calls `DartProject::set_enable_flutter_gpu(true)`;
  `linux/runner/my_application.cc` calls
  `fl_dart_project_set_enable_flutter_gpu(project, TRUE)`.
* `flutter config --enable-native-assets` (shader bundles).
* Impeller is the default desktop renderer on Flutter ≥ 3.47.
* Flutter **3.50.4 (stable)**, Dart 3.14. The `flutter_gpu_shaders` build hook
  recompiles bundles at build time with the SDK's `impellerc`.


## Vehicle tracks

Flight views use one shared world origin and camera for the primary flight
scene and the other vehicles' GPS trails. Vehicle colors identify trails and
markers. The orientation tile gives each attitude-capable vehicle its own GPU
viewport and uses the shared orbit direction across those viewports.

The satellite terrain layers blend in a single drape mesh, preserving their feathered seams and the horizon fade. Terrain views omit the screen-space launch-site caption because it cannot be occluded by the terrain mesh.

The atlas clips coarse triangles against an inscribed polygon in the opaque
core of the finer tier. Coarse triangles outside the core back the feathered
transition. Clipping and stream conversion run on a worker isolate.
