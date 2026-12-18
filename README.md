# Helios

[![CI](https://github.com/birthdates/helios/actions/workflows/ci.yml/badge.svg)](https://github.com/birthdates/helios/actions/workflows/ci.yml)
[![License: GPL v3](https://img.shields.io/badge/License-GPLv3-amber.svg)](LICENSE)
[![Zig](https://img.shields.io/badge/Zig-0.17.1-f7a41d.svg?logo=zig&logoColor=white)](https://ziglang.org/)

**Helios** is a physically-based CPU path tracer and interactive Web Studio written in **Zig** with **zero external runtime dependencies**. It combines a multi-threaded global illumination engine, a 12-bin Surface Area Heuristic (SAH) BVH accelerator, procedural Perlin textures, participating media, ACES Filmic tone mapping, a pure-Zig PNG encoder, and an embedded HTTP server powering a live progressive browser studio.

![Helios — Glass & Metals Studio](docs/previews/studio.png)

---

## Gallery

All images below are rendered directly by Helios (`make previews`).

| Cornell Box (Global Illumination) | Volumetric Mist Hall (Participating Media) |
| :---: | :---: |
| ![Cornell Box](docs/previews/cornell.png) | ![Volumetric Mist Hall](docs/previews/volumetric.png) |

| Bokeh & Motion Blur (180+ Spheres) | Perlin Marble Atrium (Procedural Noise) |
| :---: | :---: |
| ![Bokeh & Motion Spheres](docs/previews/spheres.png) | ![Perlin Marble Atrium](docs/previews/marble.png) |

### Diagnostic AOVs (Render Passes)

Helios exposes built-in inspection passes to visualize surface geometry and BVH traversal cost:

| BVH Traversal Cost Heatmap | World-Space Surface Normals |
| :---: | :---: |
| ![BVH Heatmap](docs/previews/bvh_heatmap.png) | ![Surface Normals](docs/previews/normals.png) |

---

## Key Features

- **Pure-Zig Path Tracing Core** (`src/`)
  - Unbiased Monte Carlo path tracing with Russian Roulette termination and firefly luminance clamping
  - Physically-based materials: Lambertian diffuse, rough/brushed Metal conductors, Dielectric glass (IOR, Schlick Fresnel, total internal reflection, hollow negative-radius shells), Emissive area lights, and Isotropic participating media
  - Primitives: Spheres, Moving Spheres (shutter motion blur), Quads, Axis-Aligned/Rotated Boxes, Möller–Trumbore Triangles, and Constant-Medium volumetric fog boxes
  - Procedural Textures: 3D Checkerboard, Gradient Perlin Noise & Marble turbulence, UV gradients
  - Thin-lens Camera with vertical FOV, defocus blur (depth of field), and motion blur shutter interval
  - ACES Filmic tone mapping and linear-to-sRGB encoding
- **SAH BVH Acceleration Structure** (`src/bvh.zig`)
  - Flat array-backed Bounding Volume Hierarchy built with 12-bin Surface Area Heuristic splits
  - Iterative (non-recursive) stack traversal with per-ray node visit and primitive test telemetry
- **Multi-Threaded Progressive Renderer** (`src/renderer.zig`)
  - Lock-free atomic scanline work stealing across CPU cores (`std.Thread`)
  - Deterministic SplitMix64 + xoshiro256** PRNG seeded per sample and scanline
  - Diagnostic render modes: `beauty`, `normals`, `depth`, and `bvh` heatmap
- **Zero-Dependency PNG & PPM Export** (`src/image.zig`)
  - Pure-Zig PNG encoder (IHDR/IDAT/IEND, zlib stream with stored DEFLATE blocks, CRC32 & Adler32)
- **Embedded Interactive Web Studio** (`src/server.zig`, `web/index.html`)
  - Self-contained single binary (`web/index.html` is embedded at compile time)
  - Live progressive frame streaming, real-time engine telemetry (Mrays/s, BVH nodes/depth, rays traced), scene switcher, AOV selector, camera/exposure sliders, PNG download, and a live **Custom JSON Scene Editor**

---

## Quick Start

Requires **Zig 0.17.1** (no Node.js, Python, or third-party C libraries needed).

```bash
# Build and launch the interactive Helios Studio at http://127.0.0.1:8080
make run
```

Or run the CLI directly:

```bash
# Build optimized ReleaseFast binary
make build

# List built-in scenes
./zig-out/bin/helios scenes

# Render the hero scene to PNG
./zig-out/bin/helios render --scene studio --width 960 --height 540 --samples 64 --out render.png

# Render one of the included custom JSON scenes
./zig-out/bin/helios render --file scenes/orbital_glass.json --width 960 --height 540 --samples 64 --out orbital.png

# Run the multi-threaded BVH benchmark
make bench

# Run all unit tests
make test
```

### Sample JSON Scene Format

Custom scenes can be loaded via `--file path/to/scene.json` or edited live inside Helios Studio:

```json
{
  "name": "Orbital Glass",
  "camera": {
    "look_from": [0.0, 2.3, 8.2],
    "look_at": [0.0, 1.0, 0.0],
    "vfov": 34.0,
    "aperture": 0.08,
    "focus_dist": 8.3
  },
  "environment": {
    "type": "gradient",
    "top": [0.03, 0.05, 0.11],
    "bottom": [0.16, 0.20, 0.28]
  },
  "objects": [
    { "type": "sphere", "center": [0, 1.15, 0], "radius": 1.15, "material": { "type": "dielectric", "ior": 1.52 } },
    { "type": "sphere", "center": [-2.35, 0.95, -0.55], "radius": 0.95, "material": { "type": "metal", "albedo": [0.95, 0.74, 0.36], "fuzz": 0.06 } },
    { "type": "quad", "q": [-3.2, 4.8, -2.2], "u": [6.4, 0, 0], "v": [0, 0, 4.0], "material": { "type": "light", "emit": [5.5, 5.2, 4.6] } }
  ]
}
```

Ready-to-run examples are included in [`scenes/orbital_glass.json`](scenes/orbital_glass.json) and [`scenes/sunset_totem.json`](scenes/sunset_totem.json).

---

## CLI Reference

| Command | Description |
| :--- | :--- |
| `helios serve --port 8080` | Launch the embedded Web Studio server |
| `helios render [options]` | Render a built-in or JSON scene to `.png` or `.ppm` |
| `helios scenes` | List built-in showcase scenes |
| `helios bench` | Run a multi-threaded BVH throughput benchmark |
| `helios help` | Print full CLI usage |

Render options: `--scene <id>`, `--file <path>`, `--width <px>`, `--height <px>`, `--samples <n>`, `--depth <n>`, `--exposure <f>`, `--mode <beauty|normals|depth|bvh>`, `--threads <n>`, `--out <path>`.

---

## Project Layout

```text
helios/
├── build.zig                # Zig build & test configuration
├── Makefile                 # One-command build, serve, render, bench, previews
├── scenes/                  # Sample JSON scene descriptions
├── src/
│   ├── main.zig             # CLI entry point
│   ├── vec3.zig             # Vector math, ACES Filmic tone mapping, sRGB
│   ├── rng.zig              # Deterministic SplitMix64 + xoshiro256** PRNG
│   ├── ray.zig              # Ray, Interval, AABB slab test, HitRecord
│   ├── camera.zig           # Thin-lens camera with DoF & motion blur
│   ├── texture.zig          # Solid, Checker, Gradient Perlin / Marble noise
│   ├── material.zig         # Lambertian, Metal, Dielectric, Light, Isotropic
│   ├── geometry.zig         # Sphere, Quad, Triangle, Box, Volumetric medium
│   ├── bvh.zig              # 12-bin SAH BVH builder & iterative traversal
│   ├── scene.zig            # Built-in scenes & JSON scene parser
│   ├── renderer.zig         # Multi-threaded progressive path tracer & AOVs
│   ├── image.zig            # Pure-Zig PNG & PPM encoders
│   └── server.zig           # Built-in POSIX HTTP server & studio REST API
├── web/
│   ├── assets.zig           # Compile-time asset embed module
│   └── index.html           # Self-contained Helios Studio Web UI
└── docs/previews/           # Rendered showcase gallery PNGs
```

---

## License

Licensed under the [GNU General Public License v3.0](LICENSE).
