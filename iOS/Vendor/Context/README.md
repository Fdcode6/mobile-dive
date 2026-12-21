# Device accessibility context

Vendored from [Derrors/iphone-control, ictl-ax](https://github.com/Derrors/iphone-control/tree/d4c72219e7d0aae7b886983ad5c34e9d4fddb757/crates/ictl-ax) under the [MIT license](LICENSE).

Only archive, DTX, session and element handling are compiled here. The upstream node-to-WDA conversion and UI dependencies are omitted. The DTX reply uses the same return-value tag with the message header from the existing pinned idevice build. The foreground walk omits values and placeholders. The SpringBoard overlay check requests only shape and type metadata. No accessibility event stream is forwarded to Skydive.

The app-facing adapter in iOS/Native/Context.rs queries Apple's developer service over the active owner-paired connection. It returns foreground PID and bundle with coarse safety flags. A fast lookup alone does not authorize input. A full check refuses a timed-out, unreadable or incomplete tree and rechecks the foreground process before returning. It does not change device settings or walk VoiceOver focus. It cannot see every protected field or determine every screen change. Keep visual and input-freshness checks enabled.

DiveFlight.lock is the device engine lockfile from the RoamRun fork plus this local dependency. It adds no new remote package. From the staged engine/RoamRun/RoamRunDevice directory, run offline host tests with `cargo test --locked --offline --release --lib flight_context` and `cargo test --locked --offline --release -p ictl-ax --lib`.
