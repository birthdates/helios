ZIG ?= zig
PORT ?= 8080
BIN := zig-out/bin/helios

.PHONY: all build run serve render test bench clean previews

all: build

build:
	$(ZIG) build -Doptimize=ReleaseFast

run: serve

serve: build
	./$(BIN) serve --port $(PORT)

render: build
	./$(BIN) render --scene studio --width 960 --height 540 --samples 64 --out render.png

test:
	$(ZIG) build test

bench: build
	./$(BIN) bench

previews: build
	mkdir -p docs/previews
	./$(BIN) render --scene studio --width 960 --height 540 --samples 128 --depth 14 --out docs/previews/studio.png
	./$(BIN) render --scene cornell --width 800 --height 600 --samples 160 --depth 14 --out docs/previews/cornell.png
	./$(BIN) render --scene volumetric --width 800 --height 450 --samples 128 --depth 12 --out docs/previews/volumetric.png
	./$(BIN) render --scene spheres --width 960 --height 540 --samples 64 --depth 12 --out docs/previews/spheres.png
	./$(BIN) render --scene marble --width 800 --height 450 --samples 96 --depth 12 --out docs/previews/marble.png
	./$(BIN) render --scene studio --width 640 --height 360 --samples 8 --mode bvh --out docs/previews/bvh_heatmap.png
	./$(BIN) render --scene studio --width 640 --height 360 --samples 8 --mode normals --out docs/previews/normals.png

clean:
	rm -rf zig-out .zig-cache render.png
