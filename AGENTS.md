# SDK maintenance

- Target Godot 4.7+ and use native Godot GDScript APIs. Keep `GameTelemetrySDK` as the plugin and autoload, `GameTelemetrySDK/config/path` as the setting, and `addons/game_telemetry_sdk/` as the installable directory.
- Keep the runtime game agnostic and independent of the demo, GUT and Python. Preserve consumer configuration, remove only the plugin-owned autoload, and never rewrite packaged configuration at runtime.
- Preserve the existing backend contract. POST uncompressed UTF-8 JSON to exact path `/v1/events` with bearer authentication. Refuse redirects. Default to verified TLS and require an explicit override for untrusted TLS. Keep keys and payloads out of diagnostics.
- Preserve typed int64 and finite binary64 wire tokens, byte limits, metadata validation, and immutable event bytes and IDs across retries, splits, and restoration. Acknowledge only a complete 202 with the matching integer receipt.
- Preserve bounded queue and checkpoint resources, in-flight ownership, destination isolation, same-project rotation authorization, and monotonic Retry-After. Keep temporary subdivision separate from effective server limits. Concurrent memory-only workers must not need queue ownership.
- Preserve persistent privacy consent independently of event storage. Withdrawal cancels delivery and clears local pending data. Do not publish a checkpoint after opt-out or delay shutdown for network delivery.
- Document public API, configuration, or observable behavior changes in the addon README. Put repository development workflows in the root README and update this file only when a durable constraint or command changes.
- Keep the distribution addon-only. Include the consumer guide, template, and nested ignore. Exclude actual configuration, credentials, development dependencies, fixtures and caches.

## Verification

Install GUT 9.7.0 under `addons/gut/` and run these commands with a Godot 4.7+ executable.

```sh
python tests/run.py --godot godot
python tests/run.py --godot godot --export-windows
python tests/run.py --godot godot --live
python tests/run.py --package .godot/game_telemetry_sdk.zip
```

Use matching templates for the Windows export. The live test requires externally supplied disposable-project credentials. Never load developer configuration in automated tests. Preserve independent wire-level numeric checks and distinguish fixture, live ingestion, and stored analytics verification.

