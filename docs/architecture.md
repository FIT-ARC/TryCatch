# Architecture

TryCatch is a Flutter desktop ground station. `packages/serial` owns radio
hardware, connectors, byte framing and recording files. `packages/dead_reckoning`
owns pure position projection. `lib/core` contains domain calculations;
`lib/foundation` contains store, time-series and scheduling contracts;
`lib/services` owns file, network and developer-tool integration;
`lib/state` coordinates session and persisted state; `lib/ui` renders it.

## State and session ownership

Session stores expose `clear()` and never perform disk I/O during clearing.
`FlightReset` is the operator's coordinated clear entry. Replay clear, reconnect
and connector changes also clear the appropriate flight history. Persisted
stores share preference decoding, corrupt-data fallback and save behavior.
ThemeModeStore owns persisted theme selection; AppThemeMode is only a
ValueNotifier adapter for dynamic palette access.

MissionStore retains bounded, independent histories per vehicle property and
the receiver's observed packet traces. Replay timestamps come from the same
connector packet decoder operating on recorded serial data. Vehicle frame
projections supply the maps, 3D views, state events, and derived readouts.

Workspace value and chart tiles select vehicles by property support. Vehicle
colors are defined by the connector and shared by charts and flight trails.
Highlights, Nose cone, and Simulated Camera store a vehicle ID on the workspace
leaf. At display time an unavailable ID resolves to the first vehicle.

The channel health monitor uses packet traces for ten-second route and signal
statistics and per-property timestamps for freshness. Raw serial counters feed
the separate ours-versus-unknown chart.

TelemetryStore retains bounded live history and independently accumulates
session peaks and the original start time. History eviction does not reset
those aggregates. TelemetryState exposes read-only chronological TimeSeries
views and a revision for history updates. ChannelHealthNotifier privately owns
RateSeries and publishes a read-only RateSeriesView. Full recordings use
ListTimeSeries. Charts share extrema decimation; trails, maps and previews share
start-anchored stride sampling. Consumers select the fields they display.

Recording cards and the trim dialog share in-flight previews by file revision.
The recording repository computes preview profiles off the UI isolate and uses
the first raw chunk as the trim timeline origin. Trim files are finalized in
a staging directory before publication. Replay ticks and display interpolation
share a monotonic clock. Secondary vehicle history uses a read-only prefix
of its decoded series at the playhead. The 3D views cache secondary GPS
samples before selecting that prefix, and reuse the smoothed primary trail
prefix across display frames. See [3D rendering](3d-rendering.md).

Dashboard tiles have individual repaint boundaries. Replay charts cache
whole-bucket extrema for the recording and resample the bucket that crosses
the playhead, preserving the per-series connection to the future trace.

## Connection and recording lifecycle

The flight config dialog selects the connector and launch site. The port
control opens the dialog while setup is unlocked. Settings manages launch
site presets and also opens the dialog. **Save config** snapshots both
choices in the worker and opens the port picker. Its port can change
independently. Choosing a port scans available names first and opens
the chosen port directly. Connect and record start await their own worker
replies. A start request carries the connection generation captured before
resolving the recording path.

Disconnect leaves the flight setup, connector stream, recording and live
history intact. The recorder writes raw chunks only when bytes arrive, so
replay preserves gaps without adding port events to the file. The same parser
consumes the stream on live and replay paths. The launch snapshot is supplied
to connector decoding and stamped in the recording header. Missions with
wire-defined GPS origins retain those origins.

Changing flight setup disconnects and clears flight buffers after confirmation.
The worker finalizes any open recording before changing setup. Replay resolves
its mission and pad from the file without changing preferences or the worker's
live flight setup, and releases the live link before playback.

SerialWorker runs independently of UI rendering. It owns its receive ports,
reports unexpected exit/error as disconnected status, and has an acknowledged
shutdown that stops streaming, flushes and finalizes the recording, then releases
resources. Desktop quit awaits this acknowledgment. Emergency dispose remains
available for teardown. Worker recording failures report feedback without
terminating telemetry processing. File names include microseconds; Recorder
exclusively creates destinations so an existing file cannot be overwritten.
The recorder accepts telemetry and the worker reports an active recording only
after the provisional header flush succeeds. Failed startup closes the sink
and removes the incomplete destination when possible.

RecordingRepository is the application's decode entry. At most two background
decodes run concurrently. Replay frame and channel-profile accumulation share
one parser pass. Parsers advance a cursor and compact once per feed. Channel
profiles reject reversed timestamps and adapt bin width to a 20,000-bin budget.
Replay load failures settle into an error state; generation checks discard
stale completions. Whole-flight highlights, events and command positions are
derived from stable recording lists rather than recomputed per playhead tick.

## Views and terrain

Only the active screen is mounted. Session, workspace and channel history stay
in providers; transient view state and timers are disposed when leaving a screen.
TwoClickButton and its group controller share arm/confirm/sent behavior and
timer ownership for command and FSM controls. AppFeedback is the sole toast
entry, and renderer colors live in AppColors.

3D rendering is GPU-only; see [3d-rendering.md](3d-rendering.md). The 2D map
stays north-up: cursor/keyboard rotation is disabled because it bypasses
`InteractiveFlag.rotate`. The map and 3D views share a camera gesture
detector that batches mouse, touchscreen, wheel, and trackpad input and applies translation and scale
together. It waits one frame for staggered two-finger moves. Trackpad pan translates the
map or orbits the 3D camera. A trackpad pinch uses scale alone. Wheel and
trackpad zoom anchor on the cursor when follow mode is off. Zoom keeps the followed vehicle
centered at its latest fix. A manual pan releases follow mode.
Re-enabling follow recentres on the latest fix, and scheduled follow moves
read the live camera zoom. Terrain meshes
and GPU vertex conversion run in isolates. Image decoding and native texture
upload require the Flutter engine, so imagery jobs are limited to two and atlas
uploads are serialized. Context-only atlases are capped at 2 megapixels; detailed
atlases pack native pad imagery beside a smaller outer/mid column, with an
8-megapixel total cap and 4096 pixels per dimension. This preserves nearby ground
detail without restoring a large, mostly empty vertical atlas. Rasterization and
UV conversion share the same layout; tier blend order stays in one mesh.
Mip generation is disabled. GPU resources are shared between views.
Settings checks offline-map coverage on demand and keeps the last result
for the app session. Coverage counts unique URLs and excludes confirmed
provider gaps. Expired tiles remain usable offline, and refreshing them
replaces the cached copy only after a usable download.

Imagery, DEM and retained terrain caches have bounded entry counts. Eviction
drops cache references; active views retain their patches, and Flutter releases
native image handles when their Dart references are collected. Shared images
must not be disposed while a view still uses them. Temporary codecs, pictures
and decoded tile images are disposed explicitly.

Changing launch sites clears displayed terrain and elevation before the new
scene is resolved. Partial downloads record coverage and are not permanently
cached. Missing imagery/DEM retries with backoff; progressive stages upgrade
without downgrading the displayed terrain. Tile transfers have header/body
timeouts and a 4 MiB response limit.

Windows' global ExcludeSemantics is intentional: telemetry-rate semantics
updates trigger AXTree failures in the desktop bridge. Keep it unless the
underlying bridge issue is addressed and the decision is explicitly revisited.

## Public live bridge

The provider-owned LiveBridgeRuntime forwards live frames to a separate HTTP
isolate and owns its heartbeat, retry timers and ports. It restarts a crashed
bridge and coalesces pre-handshake config/frame messages. Forwarding and server
enablement require a launch site. Replay data is not forwarded.

The bridge serves read-only JSON/SSE. It caps subscriptions at 64, allows one
flush per client with only the latest pending frame, and aborts stalled/expired
sockets. SSE responses detach their sockets with a close-delimited body; the
bridge listens for read-side closure/errors to remove disconnected clients
without waiting for another frame. Removal is idempotent across read/write
failures and shutdown. A ten-minute subscription TTL bounds half-open sockets
when a network disappears without delivering a disconnect. Shutdown destroys
all owned sockets, including detached clients. The liveness lease expires even when
sharing is disabled or binding failed, allowing an orphaned isolate to exit.

## Workspace models and developer tooling

Layout constraints live in state metadata, independent of widget builders.
Camera names and labels live in a core enum; icons remain a UI extension.
WorkspaceStore only coordinates model mutations and persistence. The debug
defaults action exports JSON to `tool/workspace_codegen.dart`. The generator
uses fixed safe identifiers, escapes strings and validates/formats a temporary
file before replacing defaults. It runs only from an explicit repository root,
with a runtime debug guard. There is no upward source-file search.

The serial package's FileParser and recordingBodyOffsetOf remain supported
public APIs with tests. A test-only balanced layout builder lives in test
support. Obsolete CPU terrain projection and legacy packet/channel trackers
are retired. The channel profile chart retains its domain-specific bin rendering
and shares axis/touch helpers with telemetry charts.

## Validation

`flutter analyze`, root `flutter test` and `dart test` in
`packages/dead_reckoning` are the local gates. CI runs analysis/tests on pushes,
pull requests and manual dispatch; releases retain their own gate. Architecture
tests pin layer boundaries, colors and state re-export rules. Worker-dependent
container tests keep explicit stream subscriptions; see the agent guide.

Native GPU frame latency still needs on-device profiling: engine uploads cannot
be moved to a Dart isolate. Unit tests validate the pure geometry path and upload
budgets, but do not establish that every hardware/driver combination is free
of loading stalls.
