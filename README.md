# game-telemetry-sdk

`game_telemetry_sdk` sends structured game observations to an existing `game-telemetry` backend. The game defines its events. The addon validates, buffers, persists, and delivers them through the `Telemetry` autoload.

**Minimum engine version is Godot 4.7.** The local verification commands below cover Windows desktop and headless use. Linux, macOS, Android, and iOS are targets. See the test commands for reproducible checks.

## Install and configure

1. Copy `addons/game_telemetry_sdk/` into your project's `addons/` folder. Keep the nested `.gitignore` when copying or extracting.
2. Enable **game_telemetry_sdk** in **Project Settings → Plugins**. The plugin registers the `GameTelemetrySDK` autoload and the `GameTelemetrySDK/config/path` file setting. An existing unrelated `Telemetry` autoload must be renamed before enabling.
3. Edit `res://addons/game_telemetry_sdk/telemetry.cfg`, or select another `.cfg` under **Project Settings → Advanced Settings → Telemetry → Config**. On activation, the plugin generates a blank, disabled config when the selected in-project path is missing and its parent directory already exists. It preserves existing files and custom paths.

The distributed template lists all fields and defaults. [Configuration template](addons/game_telemetry_sdk/telemetry.cfg.example)

For a local backend, a minimal edited config looks like this.

```ini
[connection]
endpoint="http://localhost:8081/v1/events"
project_identifier="your-local-project-label"
ingestion_key="replace-with-ingestion-key"

[collection]
enabled=true
```

The endpoint must be a full HTTP or HTTPS URL with exact path `/v1/events`. Use a project-ingestion bearer key. The local identifier and a fingerprint of the key isolate queued data and are used only on the client. HTTPS verifies the server by default. Setting `allow_untrusted_ssl=true` disables certificate and hostname verification for this addon's requests, including in release builds. Use it only where you accept the risk of interception of the key and data. Redirects are refused on native platforms.

Defaults include a 5-second flush interval, up to 100 events and 512 KiB per request, a 20-second request deadline, and 1–60 seconds of exponential retry backoff before any longer server minimum. Events are limited to 32 KiB of backend-style compact ASCII JSON, 12 levels and 1,000 property nodes. The queue defaults to 10,000 events, 10 MiB, and 7 days since enqueue. Diagnostic delivery logging is off by default.

`GameTelemetrySDK.configure({...})` atomically merges flat keys into the current settings and returns a boolean. Precedence is built-in defaults, selected file, then successful runtime overrides in call order. Omitted keys keep their current values. Use `persistence_enabled` for `[persistence] enabled` at runtime. The file and Project Settings are untouched by runtime overrides. Missing or invalid startup configuration leaves collection inactive until valid configuration is applied. Inspect `get_status()` for configuration and storage diagnostics.

### Git and exports

The nested ignore rule excludes only the generated `telemetry.cfg`. Ignore any custom credential paths yourself. Back up the local configuration before replacing the addon directory during an upgrade. The workflow ZIP includes the template and nested ignore file.

In the Godot export preset's **Resources** tab, add the selected `.cfg` to the filter for non-resource files, using a project-relative pattern such as `settings/playtest.cfg`. A Git ignore rule has no effect on export inclusion. For build-specific settings, give the export preset a custom feature and add an override for `GameTelemetrySDK/config/path` using that feature. For example, `config/path.playtest="res://settings/playtest.cfg"` under `[telemetry]` applies with the `playtest` feature. Include only the selected file in the preset and exclude other configuration files and `*.cfg.example` as appropriate. CI can stage the selected config from its secret store before export.

Keys in export files or executables are extractable. Keep developer and administrative credentials out of game builds. Use Android's **Internet** export permission for network access and make sure the selected platform build and device trust the TLS chain. Web delivery is currently disabled because Godot 4.7's Web HTTP implementation follows redirects inside browser Fetch before the addon can inspect the response. Web support also requires same-origin routing or a gateway with CORS preflight for POST, Authorization, and Content-Type and exposure of Retry-After where needed. TLS verification on Web is controlled by the browser.

## Record observations

```gdscript
var run_id := GameTelemetrySDK.start_run()
var queued := GameTelemetrySDK.track("sample.completed", {
    "duration_s": 2.4,
    "successful": true,
    "samples": [1, 1.0, null],
})
GameTelemetrySDK.end_run()
```

Use the API from the main thread. `track()` reports local queue acceptance. Event names must be 1–256 characters with at least one non-whitespace character. Properties are dictionaries with String keys, including empty keys. Values can be strings, signed 64-bit integers, finite binary64 floats, booleans, null, arrays, and dictionaries. Convert engine-specific types explicitly. The addon snapshots metadata and JSON at call time, with a secure UUIDv4 and a UTC occurrence timestamp. It preserves integer and float wire types and rejects invalid, cyclic, or oversized input. For event-size checks, Unicode is counted as ASCII escapes and floats reserve at least 26 bytes each for differences in backend formatting. Batches use actual UTF-8 byte sizes.

- `start_run(id = null)` generates or sets a run ID and replaces the current run. It returns an empty string for invalid input. `end_run()` removes it.
- `set_player_id(value)` sets an explicit player ID. Pass `null` to omit the field. With no override and `anonymous_identity=true`, the default is a random ID scoped to the exact destination and persisted while persistence is on.
- `set_context({...})` merges only `player_id`, `session_id`, `run_id`, `version`, `balance_revision`, `platform`, `environment`, and `source`. Values must be nonempty strings of at most 256 characters, or `null` to omit a field. `clear_context(["player_id"])` restores the default for that field. `clear_context()` restores all defaults. A destination change clears explicit context and starts a new session. Confirmed key rotation keeps both.
- Sessions default to a fresh random ID per runtime, stable across scenes and ordinary pauses. Set `session_enabled=false` to omit the default ID. Version defaults to Godot's application version, platform to `OS.get_name()`, environment to `development`, and source to `human`. Empty configuration metadata is omitted. The addon emits no automatic gameplay or session events.

## Delivery, storage, and privacy

`flush()` schedules sending and returns immediately. `await flush_and_wait(timeout_seconds)` reports whether all events pending for the current destination at entry received matching receipts before the deadline. Events added afterward do not extend the wait. A local drop, suspension, disablement, destination change, or timeout can end the wait with `false`. Deferred work remains subject to queue limits and retry timing. Use `get_status()` for pending, in-flight, isolated, delivered and dropped counts, reasons, timeout/backoff state, recent HTTP status, session/run, and TLS mode. Configuration validity by itself says nothing about connectivity.

The addon uses one asynchronous request at a time. It acknowledges only a successful, complete HTTP 202 with a matching integer `accepted` receipt. Ambiguous responses retain exact event bytes for retry. A 429 integer Retry-After is a minimum, even above the local delay cap. Repeated transient failures back off while events remain eligible. A 408 can reduce batch size. A 413 reduces batch size and an event-specific 422 permits bounded subdivision. Only an explicitly attributable singleton rejection is dropped. Unknown singleton or global schema errors suspend delivery. Authorization, redirect, and other configuration failures also suspend it. `resume_delivery()` re-arms the active destination, including an unchanged key after the project is re-enabled.

The SDK checkpoints pending observations and anonymous IDs under `user://telemetry/` roughly every five seconds and on backgrounding or graceful exit. A checksummed, versioned snapshot is replaced by a same-directory rename. Recovery can use a complete temporary snapshot. Data since the last checkpoint can be lost on a crash, and older snapshots can replay an already accepted event. The backend deduplicates on project and event ID within retained data. The local queue accounts for wire bytes and fixed record overhead across destinations, with up to two on-disk snapshots and small fixed metadata. Expiry uses the local enqueue clock. A large backward clock change can expire future-dated queue entries. Overflow evicts the oldest eligible pending observations, protecting the in-flight batch. `persistence_enabled=false` removes the disk snapshot and keeps the current queue and identity in memory.

Use separate Godot user-data directories for concurrent workers. A loopback-only UDP port reservation keyed to the user-data path prevents simultaneous writers and is released when the process exits. If the reservation is unavailable, the addon reports `storage_in_use` and collection stays disabled. The reservation carries no data.

Changing endpoint, local project identifier, or key isolates old pending work. Returning to the exact configuration makes it eligible again. For a confirmed same-project key change, first select the old destination, then call `rotate_ingestion_key(new_key, true)`. This moves only that destination's pending queue, with its original wire bytes. The operator supplies the confirmation because an ingestion receipt cannot establish project identity.

`set_enabled(false)` stops new observations and sends. A request already in flight may finish. `set_collection_consent(false)` cancels the active request, clears local observations and anonymous IDs across destinations, and persists an opt-out marker. Check the return value and `storage_error` for a failed marker write or deletion. Previously transmitted data cannot be recalled by the client. `set_collection_consent(true)` explicitly grants local collection again. To require affirmative consent on first run, ship with `enabled=false` and enable only through the game's own consent flow. A stored opt-out takes precedence over configuration and operational enablement. Network delivery is asynchronous; serialization and bounded checkpoints run on the main thread. Shutdown checkpoints state without delaying exit for network delivery.

## Headless and diagnostic use

```gdscript
if GameTelemetrySDK.configure({
    "endpoint": OS.get_environment("TELEMETRY_ENDPOINT"),
    "project_identifier": OS.get_environment("TELEMETRY_PROJECT"),
    "ingestion_key": OS.get_environment("TELEMETRY_INGESTION_KEY"),
    "source": "simulation",
    "anonymous_identity": false,
    "enabled": true,
}):
    GameTelemetrySDK.track("simulation.observed", {"score": 42})
    await GameTelemetrySDK.flush_and_wait(15.0)
```

Run the repository's main scene for the diagnostic demo. It can use the selected file or in-memory overrides and displays actual delivery results. The key field is masked. The demo's JSON text input uses Godot's parser, which parses numbers as floats. Use typed GDScript dictionaries in games and simulations when integer fidelity matters.

Install GUT 9.7.0 by copying its `addons/gut/` into this repository. [GUT 9.7.0 release](https://github.com/bitwes/Gut/releases/tag/v9.7.0)

Run the suite with Python 3 and Godot 4.7+.

```sh
python tests/run.py --godot godot
```

On Windows, pass the full path to the Godot console executable if `godot` is a shell wrapper. With matching Windows export templates installed, pass `--export-windows` to run the exported configuration test. OpenSSL enables local TLS tests. The fixture verifies independently parsed wire types, exact request retries, failure handling, and real restart and editor-plugin behavior. Windows Godot 4.7.2 was used for the local verification.

For an authorized live check, set `TELEMETRY_ENDPOINT`, `TELEMETRY_PROJECT`, and `TELEMETRY_INGESTION_KEY` for a disposable backend project, then run `python tests/run.py --live`. This writes a mixed batch and reconstructs one duplicate delivery. It checks ingestion receipts. Analytical verification requires separate access to the backend's analytical view. Run the suite above for local failure and retry scenarios.

