# SPDX-License-Identifier: GPL-3.0-or-later
FLUTTER ?= fvm flutter
DART ?= fvm dart
CARGO ?= cargo

.PHONY: get gen analyze test rust-test check linux apk clean

get:
	$(FLUTTER) pub get

gen:
	$(DART) run build_runner build

analyze:
	$(FLUTTER) analyze

test:
	$(FLUTTER) test

rust-test:
	$(CARGO) test --manifest-path rust/Cargo.toml

check: analyze test rust-test

linux:
	$(FLUTTER) build linux --debug

apk:
	$(FLUTTER) build apk --release --target-platform android-arm64

clean:
	$(FLUTTER) clean
	rm -rf rust/target
