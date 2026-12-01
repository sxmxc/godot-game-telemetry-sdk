# game-telemetry-sdk

**GameTelemetrySDK** is an installable Godot 4.7+ addon for the existing `game-telemetry` backend. It provides game-agnostic event validation, asynchronous batching and retry, destination-isolated offline queues, and independent consent controls.

Copy `addons/game_telemetry_sdk/` into the consuming project and enable **GameTelemetrySDK** under **Project Settings → Plugins**. Fill in the generated `telemetry.cfg` and enable collection. The installable directory includes the full API, configuration reference, export instructions, and headless examples. [Consumer guide](addons/game_telemetry_sdk/README.md)

```gdscript
GameTelemetrySDK.track("sample.observed", {"count": 3, "elapsed_s": 2.0})
```

## Development

Run the repository's main scene to use the diagnostic demo. Its key field is masked, and the demo's connection overrides are in memory. The JSON editor uses Godot's JSON parser, which interprets numbers as floats. Use typed dictionaries for exact integer observations.

Install Godot 4.7+, Python 3, and GUT 9.7.0. Copy GUT's `addons/gut/` directory here. OpenSSL enables the loopback TLS test. [GUT 9.7.0](https://github.com/bitwes/Gut/releases/tag/v9.7.0)

```sh
python tests/run.py --godot godot
python tests/run.py --godot godot --live
python tests/run.py --godot godot --bench
python tests/run.py --package .godot/game_telemetry_sdk.zip
```

Pass the console executable path on Windows when `godot` is a shell launcher. Add `--export-windows` with matching export templates installed to test a release export or run the benchmark as a release executable. The automated runner starts isolated projects and user-data directories, verifies exact JSON types in Python and tests independent installation from the generated ZIP. Live verification requires `TELEMETRY_ENDPOINT`, `TELEMETRY_PROJECT`, and `TELEMETRY_INGESTION_KEY` for a disposable, authorized backend project.

The release workflow runs validation, then builds an addon-only ZIP with the consumer guide, template, and hidden ignore rule. Push a `v*` tag or run the workflow on an existing `v*` tag to publish the ZIP and SHA-256 checksum to GitHub Releases. A rerun replaces those two assets on the same release. A manual run on a branch produces Actions artifacts only.

Windows desktop, headless, and release export were exercised. Android debug APK export and its Internet permission were verified. Linux, macOS, and iOS are native targets. See the consumer guide for Web limitations.

