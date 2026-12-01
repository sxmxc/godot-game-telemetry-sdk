# GameTelemetrySDK

GameTelemetrySDK is a Godot 4.7+ client for an existing `game-telemetry` backend. Your application defines its observations and properties. The addon validates, buffers, and delivers them asynchronously, with optional offline persistence.

## Quick start

1. Copy the entire `addons/game_telemetry_sdk/` directory into your game project, including its hidden `.gitignore`.
2. Enable **GameTelemetrySDK** in **Project Settings → Plugins**. It registers the `GameTelemetrySDK` autoload and the file setting `GameTelemetrySDK/config/path`. Resolve an existing autoload with that name before enabling.
3. Edit the generated `res://addons/game_telemetry_sdk/telemetry.cfg`. Fill in the full ingestion URL ending in `/v1/events`, local project identifier, and project-ingestion key under `[connection]`. Set `enabled=true` under `[collection]`.
4. Call the autoload from the main thread.

```gdscript
var queued := GameTelemetrySDK.track("sample.observed", {"attempt": 1, "elapsed_s": 2.0})
print(GameTelemetrySDK.get_status())
```

`queued` indicates local acceptance. A later matching backend receipt increases `delivered`. 

## Configuration

The addon generates a disabled configuration on activation if the selected in-project `.cfg` is missing and its parent directory exists. It preserves existing files and the selected path when re-enabled or disabled. Create external config files yourself. Back up your selected config before replacing the entire addon directory. [Configuration template](telemetry.cfg.example)

Defaults are overridden by the selected ConfigFile, then by successful flat `configure()` calls in order. Omitted runtime keys keep their values. Runtime changes stay in memory. Unknown keys, invalid types, and invalid ranges fail validation atomically. All connection fields and explicit enablement are required for collection.

| Section | Key | Default | Meaning and constraints |
| --- | --- | --- | --- |
| connection | `endpoint` | empty | Full lowercase-scheme HTTP(S) URL with exact path `/v1/events` and optional port. Use HTTPS remotely. |
| connection | `project_identifier` | empty | Local destination label, up to 256 characters without surrounding whitespace. Use a distinct label for each backend project. |
| connection | `ingestion_key` | empty | Project-ingestion bearer key. Use the key text without a `Bearer ` prefix. |
| connection | `allow_untrusted_ssl` | false | Disables native server certificate and hostname authentication when true, including in release builds. |
| collection | `enabled` | false | Operational switch for recording and new requests. |
| collection | `environment` | `development` | Environment metadata. |
| collection | `source` | `human` | Source classification. Use `simulation` for automated playtesting if appropriate. |
| collection | `anonymous_identity` | true | Supplies a random local player ID when there is no explicit override. |
| collection | `session_enabled` | true | Supplies an automatic runtime session ID. |
| collection | `version_override` | empty | Replaces the Godot application version when supplied. |
| collection | `balance_revision` | empty | Optional build or experiment revision. |
| delivery | `batch_size` | 100 | Configured maximum events per request, 1–2,000. |
| delivery | `flush_interval` | 5.0 | Seconds before ordinary periodic sending. |
| delivery | `request_timeout` | 20.0 | Monotonic deadline in seconds for each request. |
| delivery | `max_batch_bytes` | 524288 | Maximum UTF-8 bytes for a complete body, 1,024–8,388,608. |
| delivery | `max_event_bytes` | 32768 | Individual event cap using compact ASCII accounting, 256–524,288. |
| delivery | `max_property_depth` | 12 | Maximum depth, 1–40. The properties dictionary is depth 1. |
| delivery | `max_property_nodes` | 1000 | Maximum nodes, 1–10,000. The root and each value count once. Keys add no nodes. |
| delivery | `retry_initial_seconds` | 1.0 | Base for exponential retry backoff. |
| delivery | `retry_max_seconds` | 60.0 | Local backoff cap, at least the base. Longer server Retry-After values take precedence. |
| persistence | `enabled` | true | Event and anonymous identity checkpoints. The runtime override key is `persistence_enabled`. |
| persistence | `max_queued_events` | 10000 | Total count across destinations, 1–100,000. |
| persistence | `max_queue_bytes` | 10485760 | Total UTF-8 payload bytes plus fixed per-record overhead, 256–67,108,864. |
| persistence | `max_event_age_days` | 7 | Maximum days since first local enqueue, 1–3,650. |
| debug | `logging_enabled` | false | Enables rate-limited delivery logs. They omit credentials and payloads. |

Metadata strings are capped at 256 characters. Empty configured metadata is omitted, except an empty version override falls back to the Godot application version. Delivery intervals accept finite values from 0.01 to 86,400 seconds and run on the engine's main-loop schedule. Backend limits can be lower than client settings.

The nested Git ignore covers only the addon-local `telemetry.cfg`. Ignore any other credential paths yourself. In the Godot export preset's **Resources** tab, add the selected file to the non-resource inclusion filter, such as `settings/playtest.cfg`. Exclude unselected credential files, `*.cfg.example`, and documentation where applicable. For build variants, add a custom feature to the preset and a setting override such as `config/path.playtest="res://settings/playtest.cfg"` under `[GameTelemetrySDK]`. Include the selected file for that build. Exported credentials are extractable.

Native HTTPS verifies certificates by default. Only enable `allow_untrusted_ssl` for destinations where you accept exposure to interception of events and the bearer key. Native requests refuse redirects.

Godot 4.7's untrusted TLS mode also omits Server Name Indication (SNI). For an untrusted endpoint, the TLS listener must accept connections without SNI and serve a default certificate. A listener that requires SNI may reject the handshake with `-30592` before receiving the HTTP request. [Godot TLS implementation](https://github.com/godotengine/godot/blob/4.7.2-stable/modules/mbedtls/tls_context_mbedtls.cpp#L161-L181)

## Public API

Call these methods on the main thread. The addon exposes no custom public signals. Poll `get_status()` when an operation or diagnostic display needs feedback.

| Method | Return | Behavior |
| --- | --- | --- |
| `configure(overrides: Dictionary)` | `bool` | Atomically merges flat overrides. False means the candidate failed validation or a required storage transition failed. A valid disabled configuration may be incomplete. Configuration cannot grant consent. |
| `track(event_name: Variant, properties: Variant = {})` | `bool` | Validates and records one immutable event. False means it was rejected locally. An event can be queued while delivery is suspended if collection is enabled and allowed. |
| `set_enabled(enabled: bool)` | `bool` | Applies the operational setting through configuration. Disable preserves pending data and lets an in-flight request complete. |
| `set_collection_consent(allowed: bool)` | `bool` | Grants or withdraws local consent. False means a storage operation could not complete. Withdrawal still stops this process immediately. |
| `set_context(context: Dictionary)` | `bool` | Atomically merges supported metadata for future events. Null explicitly omits a field. |
| `clear_context(fields: Array = [])` | `void` | Restores defaults for listed context keys. An empty list restores all defaults. |
| `set_player_id(player_id: Variant)` | `bool` | Sets a nonempty string ID or passes null to omit identity. Use `clear_context(["player_id"])` to restore default identity. |
| `start_run(run_id: Variant = null)` | `String` | Generates an ID or uses the supplied nonempty string. Replaces the active run and returns the ID. An invalid value returns an empty string and preserves the prior run. |
| `end_run()` | `void` | Clears run context for later events. |
| `flush()` | `void` | Schedules a send at the next eligible tick. Respects enablement, consent, suspension and backoff. |
| `flush_and_wait(timeout: float = 30.0)` | `bool` | Use `await`. Waits for matching receipts for events pending or in flight for the current destination at entry. New arrivals do not extend the wait. Returns true for an empty snapshot. Returns false on a drop, expired deadline, blocked delivery, invalid timeout, or ownership change. Up to 32 waits can be active. |
| `resume_delivery()` | `bool` | Rearms the current destination and schedules sending. Requires a configured destination and consent. Retains retry deadlines and learned server limits. |
| `rotate_ingestion_key(new_key: String, confirmed_same_project: bool = false)` | `bool` | With explicit confirmation, switches the active key and transfers that destination's pending data unchanged. Preserves its context and retry restrictions. |
| `get_status()` | `Dictionary` | Returns a diagnostic snapshot without credentials. |

## Events and application integration

Names must have 1–256 characters and contain at least one non-whitespace character. Properties must be dictionaries with String keys, including empty strings. Values support Unicode strings, signed 64-bit integers, finite binary64 floats, booleans, null, arrays, and dictionaries. Integer and float tokens retain their types, including values above 2^53 and integral floats such as `1.0`. Cycles, nonfinite numbers, non-string keys, SDK-unsupported objects and excessive depth, nodes or bytes produce local rejection. Convert engine values explicitly.

```gdscript
func record_position(position: Vector2) -> void:
    GameTelemetrySDK.track("sample.position", {"position": {"x": position.x, "y": position.y}})
```

The individual event cap counts Unicode escapes using backend-style ASCII size. Each float conservatively reserves at least 26 bytes, which can reject dense numeric payloads before the wire reaches the configured event cap. The batch cap uses the actual UTF-8 body. The addon generates UUIDv4 IDs and UTC occurrence timestamps and snapshots all metadata on `track()`.

The accepted context fields are `player_id`, `session_id`, `run_id`, `version`, `balance_revision`, `platform`, `environment`, and `source`. Supply nonempty strings of at most 256 characters or null. Platform defaults to `OS.get_name()`. Anonymous IDs are scoped to the destination and saved with persistence enabled. Memory-only clients use a transient ID if anonymity is enabled. A session spans scene changes and ordinary pauses. A new process or different destination starts a fresh session. A confirmed key rotation preserves the active session. Disable `session_enabled` or explicitly omit `session_id` for sessionless observations. Session and run operations emit no events.

```gdscript
func record_two_runs() -> void:
    for index in range(2):
        GameTelemetrySDK.start_run()
        GameTelemetrySDK.track("sample.started", {"index": index})
        GameTelemetrySDK.track("sample.finished", {"completed": true})
        GameTelemetrySDK.end_run()
```

Record at meaningful boundaries, with stable event names, property names, and types. Record at the authoritative application layer to avoid duplicate observations from presentation code. Record the final observation before clearing run context. Keep gameplay independent of delivery, limit high-frequency traffic, and reserve bounded waits for test or shutdown workflows that need them.

## Delivery and offline data

Batches send asynchronously when the interval, count, configured body size, or manual flush triggers sending. A complete successful HTTP 202 with a matching integer `accepted` count acknowledges events. Timeouts and ambiguous failures retry immutable observations. A valid integer Retry-After is a minimum. Event-specific rejection can temporarily subdivide a batch. Confirmed server count and body limits apply to that destination. An attributable bad singleton can be dropped, and unrecognized permanent errors can suspend delivery.

The queue retains pending and in-flight events within global limits. Extended outages can expire entries or evict the oldest eligible pending events. In-flight entries are protected from eviction. Persistence checkpoints occur about every five seconds and on background or graceful exit. The SDK uses an isolated snapshot and one native checkpoint thread for serialization, hashing and disk writes. Lifecycle or privacy operations may wait for a checkpoint to finish. Initial queue restoration is synchronous and large backlogs can increase startup time. A crash can lose uncheckpointed data. A restored observation may be replayed with its original ID, which the backend deduplicates while retained. Client storage cannot guarantee indefinite exactly-once delivery.

The persistent queue is owned by one process per user-data directory. It reserves two of three directory-specific UDP ports on loopback without sending packets. This tolerates a single port collision. Further collisions or platform restrictions can make persistent storage unavailable. Concurrent memory-only workers can record and deliver without reservations. They share consent when they share a Godot user-data directory. Use a separate user-data directory per persistent worker. Turning persistence off after acquiring a queue deletes the owned snapshot and leaves current pending entries in memory. Starting in memory-only mode leaves prior snapshots untouched, except when processing explicit privacy withdrawal.

Changing endpoint, project identifier, or key isolates old queued data. Returning to the original destination restores access to its retained backlog and in-process delivery state. Use this operation only when the replacement key is confirmed to belong to the same backend project.

```gdscript
func rotate_confirmed_key(replacement_key: String) -> bool:
    return GameTelemetrySDK.rotate_ingestion_key(replacement_key, true)

func resume_after_backend_recovery() -> bool:
    return GameTelemetrySDK.resume_delivery()
```

The backend provides no producer-facing project identity check. The local label and key fingerprint separate destinations and provide no protection against extracting a packaged key.

## Consent and operational settings

On first run collection is operationally disabled by default. If your application requires affirmative consent, ship with collection disabled and enable it only after your own consent flow. Operational disablement retains pending events. Withdrawal cancels the active request when possible, clears queued data and anonymous identities across local destinations, and persists a shared opt-out marker. Other processes using the same user-data directory check consent before scheduled delivery. They discard their local pending state after observing a withdrawal, including a withdrawal followed by a grant, and require a local grant or restart to collect again. An already transmitted request cannot be recalled. If a concurrent writer owns a snapshot during withdrawal, check `storage_error`. The writer clears the snapshot when it observes withdrawal, and the stored preference blocks restoration while deletion is pending. Reconfiguration and operational enablement cannot override the stored preference.

```gdscript
func apply_telemetry_preference(allowed: bool) -> bool:
    if not GameTelemetrySDK.set_collection_consent(allowed):
        return false
    return GameTelemetrySDK.set_enabled(allowed)
```

The application owns its consent interface and privacy disclosures. Consent is stored independently of event persistence.

## Diagnostics

| Field | Type and meaning |
| --- | --- |
| `configured` | bool, the three destination values are set and validated. |
| `config_error` | String, empty or startup configuration error such as `missing_config`, `unreadable_config`, or a rejected key. |
| `enabled`, `consent` | bool, operational setting and local consent state. |
| `suspended`, `background` | bool, delivery is suspended or the application is backgrounded. |
| `pending`, `in_flight`, `isolated` | int, active waiting, active submitted, and inactive destination event counts. |
| `queue_bytes`, `persisted_bytes` | int, accounted bytes in memory and bytes in owned on-disk snapshots. |
| `delivered`, `dropped`, `drop_reasons` | int, int, Dictionary. Lifetime acknowledged and discarded counts plus discard reasons such as `queue_capacity`, `queue_expired`, and `privacy`. |
| `persistence_enabled`, `storage_error` | bool and String. Configured persistence and the last storage or recovery diagnostic. |
| `consecutive_failures`, `retry_in_seconds` | int and float. Active destination failures and time until next eligible retry. |
| `last_delivery`, `last_http_status` | String and int. Last active delivery result and HTTP status, with zero when no status was observed. |
| `last_rejection` | String, latest local rejection such as `invalid_event_name`, `property_limit`, `nonfinite_property`, or `event_exceeds_batch`. |
| `session_id`, `run_id` | String or null, current correlation IDs. |
| `allow_untrusted_ssl`, `web_delivery_supported` | bool, configured native TLS override and platform delivery availability. |

| Symptom | Action |
| --- | --- |
| Missing or invalid configuration | Inspect `config_error`, select the correct file, and check the connection values and syntax. In an export, verify the selected non-resource file was packaged. |
| 401 or 403 | Check the ingestion key and whether its project is enabled. Resume after correcting the issue. Use confirmed rotation only for the same project. |
| 404, 405, 415, or redirect | Use the actual ingestion listener and exact `/v1/events` URL. Correct the gateway or configuration and resume. |
| Network or certificate failure | Inspect `last_delivery` and the retry delay. Check reachability, the URL, and the trusted chain. Native untrusted TLS is explicit. |
| 429 or suspended delivery | Let Retry-After expire. Read the last HTTP result, correct the cause of suspension, then call `resume_delivery()`. |
| Local rejection or growing drops | Inspect `last_rejection` and `drop_reasons`. Reduce event size, correct property types, or adjust appropriate queue limits. |
| Storage failure or `storage_in_use` | Check the Godot user-data directory, permissions, and concurrent writers. Use memory-only simulation workers or separate user-data directories. |
| Android or Web connectivity | Enable Android **Internet** export permission. Web delivery is currently disabled as described below. |

## Headless playtesting

Attach this script to a Node in a project with the addon enabled, then run the project with `godot --headless --path .`. A fresh source checkout may need `godot --headless --editor --import` first. Give the process the three environment variables for an authorized testing project.

```gdscript
extends Node

func _ready() -> void:
    var configured := GameTelemetrySDK.configure({
        "endpoint": OS.get_environment("TELEMETRY_ENDPOINT"),
        "project_identifier": OS.get_environment("TELEMETRY_PROJECT"),
        "ingestion_key": OS.get_environment("TELEMETRY_INGESTION_KEY"),
        "enabled": true,
        "environment": "testing",
        "source": "simulation",
        "balance_revision": "example-revision",
        "persistence_enabled": false,
        "anonymous_identity": false,
    })
    if not configured:
        get_tree().quit(1)
        return
    for index in range(3):
        GameTelemetrySDK.start_run()
        if not GameTelemetrySDK.track("simulation.observed", {"iteration": index}):
            get_tree().quit(1)
            return
        GameTelemetrySDK.end_run()
    var drained := await GameTelemetrySDK.flush_and_wait(15.0)
    get_tree().quit(0 if drained else 1)
```

Start memory-only workers with a disabled or memory-only file so they never claim or restore a persistent game queue before applying runtime overrides. Use separate Godot user-data directories when workers should also have independent consent.

## Platforms

Windows desktop and headless are verified, including a release export that loads a selected `res://` configuration and delivers to an HTTP fixture. Android debug export and its Internet permission were verified. Linux, macOS, and iOS are intended native targets. Native TLS uses Godot certificate validation. [Godot TLSOptions](https://docs.godotengine.org/en/4.7/classes/class_tlsoptions.html)

Web delivery is disabled because Godot 4.7 delegates requests to browser Fetch, which can follow redirects before the SDK can enforce redirect refusal. Web support would also need same-origin routing or gateway CORS for POST, Authorization, and Content-Type and exposed Retry-After where needed. Browser TLS policy applies regardless of the native TLS option. [Godot 4.7 browser fetch implementation](https://github.com/godotengine/godot/blob/4.7-stable/platform/web/js/libs/library_godot_fetch.js)

