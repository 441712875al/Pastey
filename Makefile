.PHONY: build engine ui test bundle run clean icon

# Rust engine (unit tests cover config, search/sort, SQLite store, clipboard rules)
engine:
	cargo build --manifest-path engine/Cargo.toml

test:
	cargo test --manifest-path engine/Cargo.toml

# Full app: Rust engine + SwiftUI frontend
build: bundle

bundle:
	./scripts/bundle.sh

run: bundle
	open dist/Pastey.app

icon:
	./scripts/make_icon.sh

clean:
	cargo clean --manifest-path engine/Cargo.toml
	rm -rf dist .build
