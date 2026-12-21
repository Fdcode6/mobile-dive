# Device accessibility context

Vendored from [Derrors/iphone-control, ictl-ax](https://github.com/Derrors/iphone-control/tree/d4c72219e7d0aae7b886983ad5c34e9d4fddb757/crates/ictl-ax) under the [MIT license](LICENSE).

The adapter in iOS/Native/Context.rs calls the foreground process lookup on the paired session. It does not walk the accessibility tree, query button labels or pass app names to the model. The app name resolver for a specific launch request is separate. The driver checks the foreground process immediately before dispatch.

DiveFlight.lock pins the dependencies used by Tools/prepare.sh.
