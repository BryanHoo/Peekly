# Peekly Memory Measurements

English · [简体中文](MEMORY_ZH.md)

This page records Peekly's measured memory use before and after each feature. Every number is `phys_footprint`, the value shown in the Memory column of Activity Monitor.

## Summary

| State | Memory |
|---|---|
| Just launched | 15 MB |
| After everyday captures | ~23 MB |
| After using each feature | 51–62 MB |

- Memory rises only the first time each feature is used. Repeated use does not add more.
- `leaks` was run 5 times and found 0 leaks every time.
- When a feature ends or a window closes, all of Peekly's own objects are freed. What remains is macOS system caches.

## Setup and method

- **Date**: 2026-12-09
- **System**: macOS 27.2, Apple silicon
- **Display**: one external 1080p display (1x) with a table-based color profile
- **Build**: development build after v1.2.5
- **Method**: each feature was used from start to finish 2–6 times. Memory was recorded while the window was open and again 12 seconds after it closed. Features were started with `peekly://` links; selections, scrolling, and key presses were scripted.
- **Tools** (all built into macOS):
  - `footprint -p`: total footprint
  - `heap`: allocations by object type
  - `leaks`: leak detection
  - `vmmap`: which memory is resident, reclaimed, or compressed

## 1. At launch

| Program | Memory |
|---|---|
| Minimal AppKit program with only a menu bar icon | 12 MB |
| Peekly just launched (menu bar icon, global shortcuts, Shelf hover strip) | 15 MB |
| Peekly after 34 minutes idle | 15 MB |
| Minimal AppKit program with one window (a label, a button, an SF Symbols icon) | 20 MB |

Idle Peekly uses 3 MB more than a minimal menu bar program and 5 MB less than a minimal program showing one simple window.

## 2. Captures only

A freshly launched process captured and copied 6 times, with no other windows opened.

| Moment | Memory |
|---|---|
| Just launched | 15 MB |
| Capture overlay open | 20 MB |
| After the first capture and copy | 23 MB |
| After captures 2–6 | 22–23 MB |
| 3 minutes idle after the last capture | 23 MB |

After each capture, a helper process scans for QR codes in the background. It uses 15 MB when done and exits on its own after idling; it is not counted above. `leaks` reported 0 after this run.

## 3. Each feature

**Run 1**: a freshly launched process used the following features in order.

| Feature | Before | After first use | After repeated use |
|---|---|---|---|
| Settings window (opened and closed 3 times) | 16 MB | 30 MB open, 29 MB closed | 29–30 MB |
| Settings, capture and copy, text translation, and Shelf, 8 rounds | 16 MB | 36 MB after round 1 | 38–42 MB in rounds 2–8 |
| OCR side-by-side window (3 times) | 39 MB | 51 MB | 51 MB |

**Run 2**: another freshly launched process (15 MB) used every feature except the Settings window. Values are cumulative.

| Feature (times) | In use | After closing | After repeated use |
|---|---|---|---|
| Capture and pin (6) | 50 MB | 42 MB | 42–43 MB |
| Scrolling capture (2) | 75–81 MB (while stitching) | 45 MB | 45 MB |
| MP4 recording (2, 10 s each) | 51 MB | 46 MB | 46 MB |
| Screenshot translation, side by side (2) | 52 MB | 51 MB | 51 MB |
| LaTeX recognition (2) | 57 MB | 55 MB | 55 MB |
| Menu bar menu | 59 MB | — | — |
| Collage (2) | 69–70 MB | 62 MB | 62 MB |

Run 1 ended at 51 MB. Run 2 ended at 62 MB and dropped to 57 MB after 10 minutes idle.

## 4. OCR helper process

Offline OCR, QR detection, and redaction run in a separate helper process (`--vision-worker`) that is not counted in the main process.

| Scenario | Helper memory |
|---|---|
| Peak while recognizing 2 lines of text | 54 MB |
| Peak while recognizing about 50 lines of text | 142 MB |
| After recognition finishes | 15–31 MB |
| After a QR-only scan | ~15 MB |

The helper exits after 25 seconds of idle time and returns all of its memory to macOS. Restarting it costs little: macOS keeps the compiled models on disk, so the first OCR in a new helper takes 0.44–0.53 s against 0.35 s in a running one. Only the first OCR after installing Peekly, updating macOS or clearing caches compiles the models (about 20 s), and Peekly does that in the background about 45 s after launch.

## 5. Leaks and cleanup

- **No leaks**: `leaks` was run 5 times, all with 0 leaks: twice in run 1, once after scrolling capture in run 2, and twice on the latest build.
- **Peekly's own objects**: after every feature had been used, only 30 live objects remained, 5.7 KB in total:
  - the main controller, shortcut and Shelf monitors;
  - empty slots for Settings and other windows (the windows themselves were destroyed).

  Controllers and views for the capture overlay, pins, scrolling capture, recording, collage, OCR, and math windows were all freed.
- **Large image buffers**:
  - After a scrolling capture, the heap still listed 29 frame-sized buffers (about 44 MB), all in the system's purgeable zone (`vmmap` shows `PURGE=E`), with 0 resident.
  - The few 1–2 MB buffers left after OCR also had 0 resident.
- **Web process**: the web process used for math preview exited after its window closed.

## 6. What the remaining 62 MB is

Taking the 62 MB at the end of run 2, `footprint` breaks it down as:

| Part | Size |
|---|---|
| malloc heap | 43 MB |
| GPU, layers, and image data | ~6.5 MB |
| Data segments, page tables, malloc metadata, thread stacks, and the 1 MB WebKit heap for math preview | ~12 MB |

At the same moment the heap listed 44 MB, by source:

| Source | Listed size | Notes |
|---|---|---|
| System framework objects | 13.5 MB | Strings and dictionaries, SF Symbols vector data (~2.5 MB), Objective-C method caches, Swift type metadata, GPU shaders, fonts, and so on. Peekly's own objects are 5.7 KB of this |
| ColorSync color transform tables | 11.7 MB | 44 blocks of 272 KB each, used to convert colors between windows and the display. A separate test found a cap of about 135 blocks (37 MB), after which old ones are evicted. Rechecked half an hour later, they used only ~3.7 MB |
| Image-sized buffers | ~9 MB | Rechecked half an hour later, the remaining blocks had 0 resident |
| Other untyped buffers | ~10 MB | System buffers that cannot be attributed to an object type |

Listed size and actual use are not always equal:

- Memory in the purgeable zone, or never written to, is listed but uses no physical memory.
- Memory the system has compressed still counts at its uncompressed size.

These caches are built the first time a kind of window appears and reused after that, which is why each feature raises memory only on first use. macOS offers no API to free them on demand.

## Optimizations in place

- Settings, Collage, OCR, Math, the Permission Guide, the capture overlay, pins, scrolling capture, recording, and the Shelf all call `malloc_zone_pressure_relief` when they close, returning free memory pages to the system, and clear the SF Symbols cache when possible.
- Capture history thumbnails are not decoded at launch. The Shelf is destroyed together with its large thumbnails 30 seconds after it hides.
- Each capture's 212×124 Shelf thumbnail stays in memory only until it is written to disk, then is freed and read back from disk when needed (since 2026-12-09). Before this change, every capture kept an extra 112 KB if the Shelf was never opened; after it, 3 captures in a row leave 0 bitmap memory (`CG Raster Data`).

## Reproduce it yourself

```bash
P=$(pgrep -x -P 1 Peekly)        # main process; without -P 1 the OCR helper is included too
footprint -p $P | head -3       # total footprint, matching Activity Monitor's Memory column
leaks $P | grep 'leaks for'     # leak check
heap $P | awk '$NF=="Peekly"'    # Peekly's own live objects
vmmap --summary $P              # resident, dirty, and compressed memory by type
```

Run them before and after using a feature and compare the `footprint` numbers. Repeat the same feature a few times to see whether the number keeps rising.
