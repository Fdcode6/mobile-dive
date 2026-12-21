# Native phone dependencies

These are local source forks. Each carries its own MIT license. Mobile Dive builds the device library from these sources. No upstream app runs alongside it.

| Origin | Revision | Code used |
|---|---|---|
| [mh-mobile/RoamRun](https://github.com/mh-mobile/RoamRun/tree/4be01ce4711f9067368de9c8833da6fcf1a2d00d) | v0.15.0 | Rust/RoamRunDevice and license notices |
| [Derrors/iphone-control](https://github.com/Derrors/iphone-control/tree/d4c72219e7d0aae7b886983ad5c34e9d4fddb757) | v0.5.1 | crates/ictl-device/src/media.rs, packet reassembly and associated tests |

The RoamRun fork exposes a C interface for a live frame reader with a retained tunnel and independent touch input. Mobile Dive uses the paired device services for input and local foreground checks. ScreenCaptureKit supplies live frames. The iphone-control fork isolates the HEVC reassembly code in a dependency-free crate. It orders RTP packets, reconstructs fragmented frames, preserves HEVC parameter sets, and requests recovery after loss. The surrounding daemon, accounts, installation scripts, automatic unlock, and web console are outside the CLI integration.

Keep both LICENSE files and RoamRun/THIRD-PARTY-LICENSES.txt with builds. Cargo.lock pins the idevice fork. Build with the Rust version in RoamRun/RoamRunDevice/rust-toolchain.toml. Review upstream changes and run make extended when updating either dependency.
