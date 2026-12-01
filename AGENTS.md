# Working in this repository

- Installable code lives under `addons/game_telemetry_sdk/`. Keep it independent of the demo, GUT, Python, and game-specific events. Use Godot 4.7+ and native GDScript APIs.
- Keep the addon folder name, the public `GameTelemetrySDK` autoload, and the `GameTelemetrySDK/config/path` setting stable. Preserve consumer settings and local files when enabling/disabling the plugin. Remove only the plugin-owned autoload.
- The selected ConfigFile owns deployment settings. Runtime overrides merge atomically in memory. The generated addon-local `telemetry.cfg` is Git-ignored and must stay out of the addon ZIP. The export preset owns non-resource file inclusion.
- Send only UTF-8 JSON `{"events":[...]}` to exact path `/v1/events` with the bearer header. Preserve envelope field names and omit server-assigned fields. Leave redirects disabled and use verified TLS except for an explicit `allow_untrusted_ssl` override. Never log bearer values or raw payloads.
- Validate envelope and properties on the main thread. Preserve exact int64 and finite binary64 tokens and UTF-8/ASCII limits. Never parse and reserialize an existing event. Retry, split and restore with the same ID, timestamp and bytes.
- Acknowledge only a complete 202 with the matching integer `accepted` count. Respect monotonic backoff and Retry-After on manual flush. Keep one owned in-flight batch and ignore obsolete completions. Retain ambiguous data and bound subdivision and diagnostics.
- Scope queued observations by full endpoint, local project identifier and key fingerprint. Only explicitly confirmed same-project rotation can change credential ownership. Store no plaintext keys in runtime state. Apply limits across all destinations, including in-flight observations.
- Operational disablement preserves pending data. Consent withdrawal clears all local destinations and identities, cancels delivery, and must survive restart. Load consent before collecting or restoring observations. Preserve single-writer ownership of `user://telemetry/`. Do not delay exit for network delivery.
- Keep verification claims platform-specific. A loopback fixture verifies client behavior. A live acceptance receipt verifies ingestion, and stored types/deduplication require separate analytical access.

## Verification

Install GUT 9.7.0 under `addons/gut/` for development only. Use a Godot 4.7+ executable.

```sh
python tests/run.py --godot godot
python tests/run.py --godot godot --export-windows
python tests/run.py --godot godot --live
```

The Windows option requires matching export templates. The live probe requires the three externally supplied `TELEMETRY_*` connection values for a disposable project. Never put live credentials in tests or repository configuration. The Python runner isolates user data and verifies wire types with its own JSON parser.

