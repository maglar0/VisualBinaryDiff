# Visual Binary Diff

[![Build](https://github.com/maglar0/VisualBinaryDiff/actions/workflows/build.yml/badge.svg)](https://github.com/maglar0/VisualBinaryDiff/actions/workflows/build.yml)

A native macOS visual diff for large binary files: two byte-distribution heatmaps, red changed lines, blue extra data, and zoom down to individual bytes.

**Vibe Coded using DeepSeek Harness and the DeepSeek V4.1 Flash 1214 model.**

> **Author's statement:** I promise that I did not insert any kind of malware or spyware into this program. However, I did not check or audit the generated code, and I cannot take responsibility for what the LLM did or for any bugs, security issues, or unintended behavior it may contain. Use at your own risk.

![Visual Binary Diff screenshot](docs/screenshot_1.png)

## Build & run

Requires macOS 14+ and a Metal-capable Apple Silicon Mac (Swift 5.9+ toolchain).

```sh
./scripts/build_app.sh          # builds ./VisualBinaryDiff.app (release)
open VisualBinaryDiff.app
```

During development:

```sh
swift build
swift test
```

## Using it

- **Open files:** click **Open…** in either column, or drop one file onto either column. Drop two files at once onto either column to fill both (first becomes left, second right).
- **Zoom:** pinch with two fingers on the trackpad, or hold **⌘** (or **Option**) while scrolling the mouse wheel / trackpad. Zoom is anchored under the pointer. You cannot zoom out past the larger file filling the canvas height.
- **Pan:** scroll normally while zoomed in. The smaller file stays top-aligned and proportional, so equal block offsets line up horizontally.
- **Copy / drag:** each file header shows its name, full SHA-256, and size in bytes plus a human-readable unit. Drag the filename to drag out the full path; drag the SHA-256 value to drag out the hash. Both copy buttons and the right-click **Copy** menu copy the full value.
- **Compare with clipboard:** double-click a file’s SHA-256 hash. If the clipboard contains a 64-character hex SHA-256 (whitespace is ignored/removed), a small window shows the file hash and clipboard hash one over the other, coloring matching characters green and differing characters red (case-insensitive), with an **Identical** / **Different** status and an **OK** button.
- **Native macOS behavior:** uses a native split view with a thin central divider, subtle horizontal separators, and flat edge-to-edge columns; follows the system light/dark appearance (including the canvas background and hash comparison window); uses a unified title bar/toolbar with labeled Open Left, Open Right, Swap, and Zoom to Fit actions; provides standard menu commands and shortcuts (⌘O, ⇧⌘O, ⇧⌘S, ⌘=, ⌘−, ⌘0); shows the file kind in each header; includes a Same/Changed/Additional legend in the quiet status bar; and remembers the main window’s frame across launches.
- **Diff markers on Retina:** the actual heatmap content is inset slightly inside each column, leaving a margin around it. Changed lines are also marked by short solid-red bars in the left/right margins (stopping short of the column edges), and each run of consecutive changed lines is extended by one pixel line above and below in those outside-content margin bars. This makes small differences much easier to spot without affecting the data inside the content area.
- **Reading state:** the status bar shows **Reading…** with live per-file read speeds (average of the last 10 seconds) and switches to a **Done…** summary when everything is ready; errors appear in red. The map fills in incrementally as blocks become available. When both files finish, the status distinguishes identical files from the case where the smaller file matches every byte at the start of the larger file (the smaller file’s final partial block is compared byte-for-byte against the corresponding block in the larger file), reporting how many extra bytes the larger file has.

## Implementation notes

- **Core (`Sources/VBDCore`)**
  - 64 KiB blocks. Per block: 256 × `UInt16` byte-value counts clamped at 65535 (512 B) and a truncated 128-bit SHA-256 block hash (16 B), stored in two page-aligned allocations so Metal can wrap them without copying.
  - Superblock levels every 8 blocks: counts are averaged (with the clamped-all-same 65536 case restored before averaging and clamped again), and hashes are SHA-256 over the concatenated child hashes truncated to 128 bits. Levels are built incrementally in order while reading.
  - Reading pipeline: a reader fills pooled 64 KiB buffers, and three independent workers handle the full-file SHA-256 (serial, high QoS, in file order), per-block truncated SHA-256, and byte counting. A bounded pool provides backpressure and overlap between disk reads and CPU work.
  - `ReadCoordinator` identifies the whole backing disk for each file using `statfs` plus DiskArbitration (with `URLResourceValues` and removable/media metadata fallbacks — some external volumes report `volumeIsInternal = nil`). Two files read in parallel on different drives or on the same internal drive; two files on the same external drive alternate 64 MiB chunks, with only one reader issuing disk reads at a time.
- **Rendering (`Sources/VisualBinaryDiff`)**
  - Metal shader draws the overview directly from the count hierarchy and prefix-sums of changed and additional block hashes. Brightness is `230 * (1 - log2(1 + n) / 16)`. Changed blocks are marked with a luminance-preserving red tint mixed at 26–78 % strength: dark peaks stay dark and light areas become red, so the gray distribution pattern remains visible. Additional blocks (present only in the larger file) use a luminance-preserving blue tint at a lighter 12–32 % strength. Bright red is reserved for error states.
  - A base-8 hierarchy range query aggregates full blocks efficiently for each pixel line.
  - When a block covers more than one pixel line (`bytesPerPixel < 65536`), a byte-level renderer memory-maps the files, builds a per-pixel-line histogram from the actual bytes, compares bytes at the same offsets, and produces the pane texture (asynchronously for large visible ranges, coalescing stale requests). Matching bytes stay neutral gray, differing bytes get a luminance-preserving red tint (26–78 %), and bytes beyond the shorter file get a lighter blue tint (12–32 %), so the underlying dark/light pattern stays visible. At maximum zoom one pixel line is one byte.
  - The differing-block prefix map first checks equal aligned superblocks via their "hash of hashes" to skip runs of equal leaves, then falls back to truncated block hashes.
- **Tests** cover store layout, aggregation including saturation, hashing, the concurrent pipeline, read coordination/alternation, zoom/pan clamping, and byte-level detail rendering.

## License

[The Unlicense](LICENSE) — this software is released into the public domain.

Original specification: [docs/spec.txt](docs/spec.txt). The app has since been iterated on beyond it.
