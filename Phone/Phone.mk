# Optional native iOS 27 support. No external phone utilities at runtime.
ENGINE := Phone/Vendor/RoamRun/RoamRunDevice
PHONE_SWIFT := $(wildcard Phone/Sources/*.swift Phone/Vendor/RoamRun/DeviceControl/*.swift)
PHONE_LIB := build/rust/release/libroamrun_device.a
PHONE_ARCHIVE := $(abspath build/rust)
PHONE_FLAGS := -swift-version 5 -O -D PHONE -target $(ARCH)-apple-macosx14.0 -I $(ENGINE)/include -L build/rust/release -lroamrun_device -framework AudioToolbox -framework VideoToolbox -framework SystemConfiguration -framework Security
.PHONY: iphone phone-test
iphone: build/iphone/skydive-mac-cli

$(PHONE_LIB): $(wildcard $(ENGINE)/src/* $(ENGINE)/Cargo.* Phone/Vendor/iphone-control/*.rs)
	cd $(ENGINE) && MACOSX_DEPLOYMENT_TARGET=14.0 CARGO_TARGET_DIR="$(PHONE_ARCHIVE)" cargo build --locked --release

build/iphone/skydive-mac-cli: $(SRC) $(PHONE_SWIFT) $(PHONE_LIB) $(wildcard $(ENGINE)/include/*) Phone/Phone.mk
	mkdir -p $(@D)
	xcrun swiftc $(PHONE_FLAGS) $(SRC) $(PHONE_SWIFT) -o $@.new
	codesign --force --sign - --identifier io.github.pallavag.skydive-mac-cli.iphone $@.new
	mv $@.new $@

phone-test: iphone orientation-test
	cd $(ENGINE) && MACOSX_DEPLOYMENT_TARGET=14.0 CARGO_TARGET_DIR="$(PHONE_ARCHIVE)" cargo test --locked --release
	cd Phone/Vendor/iphone-control && MACOSX_DEPLOYMENT_TARGET=14.0 CARGO_TARGET_DIR="$(PHONE_ARCHIVE)" cargo test --locked
	xcrun swiftc $(filter-out -O,$(PHONE_FLAGS)) $(filter-out Sources/main.swift,$(SRC)) $(PHONE_SWIFT) Phone/Tests/main.swift -o build/phone-tests
	build/phone-tests
	/bin/sh tests/cli.sh build/iphone/skydive-mac-cli

# Native voice companion. These targets never change system audio during tests.
.PHONY: live-mac live-ios live-test
live-mac: $(PHONE_LIB)
	sh Phone/Live/Build/mac.sh

live-ios:
	sh Phone/Live/Build/ios.sh

live-test:
	sh Phone/Live/Audio/Tests/check.sh
	sh Phone/Live/Shared/Tests/test.sh
	sh Phone/Live/iOS/Tests/check.sh

# Pure image/input geometry: no GUI, device connection, permissions or production data.
.PHONY: orientation-test viewer-test
build/orientation-tests: Phone/Sources/FrameOrientation.swift Phone/Tests/Orientation/main.swift | build
	xcrun swiftc -swift-version 5 -warnings-as-errors $^ -o $@

orientation-test: build/orientation-tests
	build/orientation-tests

# Exercise the real viewer with synthetic frames and an unconnected device session.
viewer-test: iphone
	xcrun swiftc $(filter-out -O,$(PHONE_FLAGS)) $(filter-out Sources/main.swift,$(SRC)) $(PHONE_SWIFT) Phone/Tests/Viewer/main.swift -o build/viewer-tests
	build/viewer-tests
