# AURALIS

A native macOS app that turns the desktop into a continuously evolving, procedurally generated 3D environment, which will later be influenced by music.

**Status: Phase 1 is complete. Phase 2 is in progress: milestones 2.1 (HDR rendering pipeline and bloom), 2.2 (GPU particles), 2.3 (environment composition), 2.4 (materials and lighting), 2.5 (atmosphere) and 2.6 (camera and composition) are done.** There's no audio yet. That starts in Phase 3.

## What works today

| Feature | State |
|---|---|
| Menu bar agent app (no Dock icon) | Implemented, launched and checked |
| Metal setup, shader compile, pipeline | Implemented, covered by tests |
| Ray-marched organic SDF body, animated with noise | Implemented, seen on the real desktop |
| HDR pipeline: scene + depth → particles → bloom → tone map | Implemented, covered by tests, checked in offscreen renders |
| GPU particles (24,000, curl-noise flow around the organism) | Implemented, covered by tests, checked in offscreen renders |
| Several structures at different depths (anchor, satellites, middle and distant layers) that emerge and dissolve over minutes | Implemented, covered by tests, checked in offscreen renders; **not yet watched live over a full life cycle** |
| Four material families (pearl, glass, velvet, luminous) and five palette moods that crossfade over minutes, with an orbiting key light | Implemented, covered by tests, checked in offscreen renders; **mood crossfades not yet watched live** |
| Noise-shaped fog volume with key-light scattering and soft light shafts | Implemented, covered by tests, checked in offscreen renders; **live cost measured only briefly** |
| Slow autonomous camera drift, with long lingering passages and a dolly that keeps the organism from overfilling the frame | Implemented, covered by tests, checked in offscreen renders |
| Composition around the desktop: the organism is framed into the open area, and the menu bar, Dock, desktop-icon band and Stage Manager strip become calm zones (dimmer, softer, less saturated) | Implemented, covered by tests, checked in offscreen renders; menu bar and Dock exact, **icon band estimated** (two columns on the right, sized from Finder's settings), Stage Manager strip best effort; **not yet watched live** |
| Desktop-level window (above wallpaper, below icons and apps) | Implemented; window order checked with `CGWindowListCopyWindowInfo` and a screenshot |
| Auto-idle when the window is fully covered | Implemented; seen once in the logs |
| Auto-idle when displays sleep | Implemented, **not yet tested** |
| Pause/Resume and Enable/Disable menu items | Implemented, **not yet clicked through and checked** |
| Re-fit the window on resolution change | Implemented, **not yet tested** |
| Multiple displays, Spaces, full-screen apps | **Not supported or tested yet** (Phase 5) |

## Requirements

- Apple Silicon Mac running macOS 15 or later (developed on an M1 MacBook Air with macOS 26.7.3)
- Xcode 27.2 or later, with the Metal Toolchain component installed (`xcodebuild -downloadComponent MetalToolchain`)

## Build, test and run

```bash
xcodebuild -project AURALIS.xcodeproj -scheme AURALIS -configuration Release -derivedDataPath build/DerivedData build
xcodebuild -project AURALIS.xcodeproj -scheme AURALIS -derivedDataPath build/DerivedData test
open build/DerivedData/Build/Products/Release/AURALIS.app
```

Or open `AURALIS.xcodeproj` in Xcode and press Run. The app appears as a hexagon-grid icon in the menu bar, with no Dock icon. Choose **Quit AURALIS** to get your normal wallpaper back.

Performance numbers are written to the system log every 10 seconds. Use `/usr/bin/log` because a shell alias may shadow `log`:

```bash
/usr/bin/log show --last 1m --info --style compact --predicate 'subsystem == "local.auralis.AURALIS" AND category == "Performance"'
```

## Measured performance (M1, 1440×900 pt Retina, Release build)

| Metric | Value |
|---|---|
| Frame rate | 30.0 FPS (capped on purpose) |
| GPU time per frame | ~8.9 ms live at 1080×675 px for 2.5, from one short sample; 2.6 not yet measured live (~4.6–4.8 ms offscreen at full GPU clock) |
| CPU use | ~6% |
| Memory | ~65 MB |
| GPU utilization (IOAccelerator) | ~35–45% (system idle baseline ~6–8%) |

GPU cost is within the Phase 2 target (about 10 ms), but with little headroom since the atmosphere of 2.5. Live figures for 2.5 and 2.6 still need measuring in a session where the desktop stays visible: both attempts so far idled within seconds because the desktop was covered. See `DEVELOPMENT_LOG.md`.

## Documentation

- `ARCHITECTURE.md`: the modules and how data flows between them
- `TECHNICAL_DECISIONS.md`: the decisions made, with the alternatives considered
- `DEVELOPMENT_LOG.md`: progress by milestone, measurements and known issues
