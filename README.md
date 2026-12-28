# Visual Binary Diff

A native macOS (Apple Silicon) visualizer for differences between binary files, including multi-GiB files. Each column shows a 256-column byte-value distribution heatmap of one file, with differing regions tinted red. Zooming in switches from the compact block/superblock view to the actual bytes of the files.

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

You can also open two files directly from the command line (useful for scripts):

```sh
./VisualBinaryDiff.app/Contents/MacOS/VisualBinaryDiff /path/to/left.bin /path/to/right.bin
```

## Using it

- **Open files:** click **Open…** in either column, or drop one file onto either column. Drop two files at once onto either column to fill both (first becomes left, second right).
- **Zoom:** pinch with two fingers on the trackpad, or hold **⌘** (or **Option**) while scrolling the mouse wheel / trackpad. Zoom is anchored under the pointer. You cannot zoom out past the larger file filling the canvas height.
- **Pan:** scroll normally while zoomed in. The smaller file stays top-aligned and proportional, so equal block offsets line up horizontally.
- **Copy / drag:** each file header shows its name, full SHA-256, and size in bytes plus a human-readable unit. Drag the filename to drag out the full path; drag the SHA-256 value to drag out the hash. Both copy buttons and the right-click **Copy** menu copy the full value.
- **Compare with clipboard:** double-click a file’s SHA-256 hash. If the clipboard contains a 64-character hex SHA-256 (whitespace is ignored/removed), a small window shows the file hash and clipboard hash one over the other, coloring matching characters green and differing characters red (case-insensitive), with an **Identical** / **Different** status and an **OK** button.
- **Reading state:** the column borders are grey while reading and switch to black when the full file hash and all blocks are ready (red on error). The canvas fills in incrementally, and the bottom status bar shows live read speeds (average of the last 10 seconds) and the overall state / differing block count. When both files finish, the status distinguishes identical files from the case where the smaller file matches every byte at the start of the larger file (the smaller file’s final partial block is compared byte-for-byte against the corresponding block in the larger file), reporting how many extra bytes the larger file has.

## Implementation notes

- **Core (`Sources/VBDCore`)**
  - 64 KiB blocks. Per block: 256 × `UInt16` byte-value counts clamped at 65535 (512 B) and a truncated 128-bit SHA-256 block hash (16 B), stored in two page-aligned allocations so Metal can wrap them without copying.
  - Superblock levels every 8 blocks: counts are averaged (with the clamped-all-same 65536 case restored before averaging and clamped again), and hashes are SHA-256 over the concatenated child hashes truncated to 128 bits. Levels are built incrementally in order while reading.
  - Reading pipeline: a reader fills pooled 64 KiB buffers, and three independent workers handle the full-file SHA-256 (serial, high QoS, in file order), per-block truncated SHA-256, and byte counting. A bounded pool provides backpressure and overlap between disk reads and CPU work.
  - `ReadCoordinator` identifies the whole backing disk for each file using `statfs` plus DiskArbitration (with `URLResourceValues` and removable/media metadata fallbacks — some external volumes report `volumeIsInternal = nil`). Two files read in parallel on different drives or on the same internal drive; two files on the same external drive alternate 64 MiB chunks, with only one reader issuing disk reads at a time.
- **Rendering (`Sources/VisualBinaryDiff`)**
  - Metal shader draws the overview directly from the count hierarchy and a prefix-sum of differing block hashes. Brightness is `230 * (1 - log2(1 + n) / 16)`. Red opacity is 30 % for one differing block in a line, rising to 85 % when all blocks in the line differ.
  - A base-8 hierarchy range query aggregates full blocks efficiently for each pixel line.
  - When a block covers more than one pixel line (`bytesPerPixel < 65536`), a byte-level renderer memory-maps the files, builds a per-pixel-line histogram from the actual bytes, compares bytes at the same offsets, and produces textures for both panes (asynchronously for large visible ranges, coalescing stale requests). At maximum zoom one pixel line is one byte.
  - The differing-block prefix map first checks equal aligned superblocks via their "hash of hashes" to skip runs of equal leaves, then falls back to truncated block hashes.
- **Tests** cover store layout, aggregation including saturation, hashing, the concurrent pipeline, read coordination/alternation, zoom/pan clamping, and byte-level detail rendering.
