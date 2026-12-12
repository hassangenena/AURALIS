# AURALIS

A native macOS app that turns the desktop into a continuously evolving, procedurally generated 3D environment, which will later be influenced by music.

**Status: Phases 1 and 2 are complete: milestones 2.1 (HDR rendering pipeline and bloom), 2.2 (GPU particles), 2.3 (environment composition), 2.4 (materials and lighting), 2.5 (atmosphere), 2.6 (camera and composition) and 2.7 (tuning) are done. Phase 3 (audio) is complete: 3.1 (analysis core), 3.2 (system audio capture), 3.3 (audio debug window) and 3.4 (verification). Phase 4 (music-reactive behaviour) is complete: 4.1 (BehaviorEngine, continuous adaptation), 4.2 (structure, surface, colour and camera responses) and 4.4 (adaptive normalization, soft limits, stronger response, behaviour view) are done; 4.3 (expressive reactions) was built and tried live, then removed at the owner's request (TD-020). Phase 5 (desktop application integration) is in progress: 5.1 (settings window, quality presets, visual controls, faster and beat-level music response, organism responses) is done; 5.2 (multiple displays) is implemented and tested in code but **not yet seen on a second display**; 5.3 (sleep and wake, Spaces, Mission Control, full-screen apps, power-saving performance mode) is done; 5.4 (startup and everyday use) is next.**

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
| Slow autonomous camera drift, with long lingering passages, a dolly that keeps the organism from overfilling the frame, and slow "wide passages" where the lens opens and the world behind the organism shows | Implemented, covered by tests, checked in offscreen renders over 3 hours of world time |
| Composition around the desktop: the organism is framed into the open area, and the menu bar, Dock, desktop-icon band and Stage Manager strip become calm zones (dimmer, softer, less saturated) | Implemented, covered by tests, checked in offscreen renders; menu bar and Dock exact, **icon band estimated** (two columns on the right, sized from Finder's settings), Stage Manager strip best effort; **not yet watched live** |
| Desktop-level window (above wallpaper, below icons and apps) | Implemented; window order checked with `CGWindowListCopyWindowInfo` and a screenshot |
| Auto-idle when the window is fully covered | Implemented; seen once in the logs |
| Auto-idle when displays sleep | Implemented, **not yet tested** |
| Pause/Resume and Enable/Disable menu items | Implemented, **not yet clicked through and checked** |
| Re-fit the window on resolution change | Implemented, **not yet tested** |
| Multiple displays (5.2) | Implemented and covered by tests: one desktop window per display, all showing the same moment of the same world, each framed for its own screen (aspect, menu bar, Dock); each display pauses on its own while covered; displays can be turned off in Settings → Displays or the menu's **Displays** submenu (remembered by display UUID; new displays are on by default); windows follow displays being connected, removed or rearranged. Checked live on the built-in display only: **not yet seen on a second display**. Each display adds its own GPU cost |
| Spaces, Mission Control, full-screen apps (5.3) | Checked live by the owner: the environment stays on the desktop across Space switches and Mission Control, and pauses while a full-screen app covers it (occlusion re-read on every Space change) |
| Sleep and wake (5.3) | Rendering and audio capture stop before sleep; after wake the windows are reconciled with the displays and capture restarts after 2 s. Checked live by the owner (system log shows a sleep/wake with AURALIS running and no errors after wake) |
| Performance mode (5.3) | Settings → Rendering quality and the menu: **Automatic** (default) renders at Low quality on battery, in Low Power Mode or when the Mac is hot; **Always On**; **Off** (a critically hot Mac still saves). Checked live: on battery with Low Power Mode, GPU 17 → 7 ms per frame at 30 FPS; switching on plug-in and unplug checked by the owner |
| Audio analysis: FFT (vDSP), six frequency bands, RMS, peak, spectral centroid, flux, onset strength, energy variation, dynamic range, smoothing and transient pulses | Implemented and tested with synthetic signals; checked live against a generated test signal (levels, bands, centroid) |
| System audio capture (Core Audio process tap, TD-019) | Implemented and working live. Off by default: turn on **Audio Analysis** in the menu bar menu and allow **System Audio Recording** when macOS asks. Audio is analysed in memory only, never recorded or sent. With the current ad-hoc signing, macOS asks again after every rebuild. |
| Music-reactive behaviour, continuous layer (4.1) | Implemented, covered by tests, and seen live with music: while music plays the world eases (over a few seconds) into faster, brighter particles, deeper surface deformation, a little more light and glow and a slightly quicker drift; when it stops it eases back over 5–15 s. Since 4.2 also: deep bass makes the large forms flow and twist more and lets them grow slightly (at most 8%); mids speed up the surface drift; bright music cools the light and bass-heavy music warms it; the camera floats gently while music plays. All seen live with music. Since 4.4 the response adapts to each track: every signal is judged 70% against its own last ~10 s and 30% by its absolute level, so loud masters keep their dynamics and quiet tracks still respond; light, glow, deformation and particle responses are stronger; offsets ease into their limits. The owner found the strength about right. No beat or event effects (removed by the owner's choice in 4.3). Mapping is data (`MappingConfiguration`); only sensitivity and reactivity are exposed in settings |
| Settings window and quality presets (5.1) | Implemented, covered by tests and used live. Menu bar → **Settings…** (⌘,). Low / Medium / High switch live (resolution, ray-march steps, particle count, bloom; all 30 FPS; there is no separate material or lighting quality yet). Sliders for overall intensity, deformation, particle density, movement speed, lighting, colour variation, camera movement, audio sensitivity and reactivity; toggles for particles, glow and atmosphere; Restore Defaults. Everything persists across launches. The menu bar has Quality, Visual Intensity and Motion Intensity. A quality change respawns the particles; the Glow toggle does not remove the sky halo |
| Faster, beat-level music response (5.1) | Implemented, covered by tests and checked live. Shape, light, colour and camera follow the music 2–3× faster than in 4.4. Kicks flash light and glow (only true kicks: the low end must jump more than the mids and the sub-bass with the bass, so snares and toms do not trigger it; the kick's camera push and swell were removed at the owner's request); snares flash the glow and cool the colour briefly. Once the beat tracker locks onto the tempo (usually 10–15 s into a song), kicks and snares are shown ~0.11 s ahead of the sound to cover the capture-to-screen delay: AURALIS learns which sixteenth-note positions of the bar hold a kick or a snare and predicts those, including syncopated ones. Hits outside the learned pattern (and swung or triplet drums) are shown when detected, ~0.1 s late. The owner found the timing on time. The 2 s Audio log line reports tempo, lock and predicted/detected hit counts. **Reactivity** (0–200%) scales speed and hit strength |
| Organism responses to musical content (5.1) | Implemented, covered by tests and checked live. Voice-range tonal sound stretches the body and lights glowing veins inside it; chord and note changes crease the skin, flash the inner light and twist the body; hi-hats make the skin shiver; the inner light's colour follows the harmonic centre; louder sections grow the lobes outward. "Voice" is a spectral estimate (a lead synth or guitar counts too). The first skin version (sine ripples and bands) looked cheap to the owner and was replaced by noise-based shiver and wrinkles, which the owner found better |
| Audio debug window | Implemented: menu bar → **Audio Debug…** (⌘D). It shows capture status, six band meters (smoothed bar, raw line), 10 s traces of loudness, brightness, flux with onsets and transient pulses, energy variation and dynamic range, a raw/smoothed value table and, since 4.4, a Behaviour panel (presence, each signal's position in its recent range, every target's offset against its limits). **Freeze** holds the traces. The window costs about 15% of a core while open (Release) and nothing when closed. Features are also logged every 2 s: `log show --info --predicate 'subsystem == "local.auralis.AURALIS" AND category == "Audio"'` |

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

### Install into Applications

```bash
Tools/install.sh
```

Builds Release, quits a running AURALIS and copies it to `/Applications/AURALIS.app`, so it opens from Spotlight (⌘Space → AURALIS) and Launchpad. Run it again after changes: the copy in Applications does not update by itself. Each new build may ask for System Audio Recording permission again (ad-hoc signing).

### Icon

The app icon (a glowing organism) and the menu bar mark are drawn by `Tools/make_icon.py` (numpy + Pillow, deterministic) into `AURALIS/Assets.xcassets` (`AppIcon`, and `MenuBarIcon` as a template image).

## Measured performance (M1, 1440×900 pt Retina, Release build)

| Metric | Value |
|---|---|
| Frame rate | 30.0 FPS (capped on purpose) |
| GPU time per frame, live | 6.8–9.2 ms at 1080×675 px (2.5–2.7 builds, a few minutes each) |
| GPU work per frame, saturated throughput | 2.4–3.9 ms (see below) |
| CPU use | ~6% |
| Memory | ~30–65 MB |
| GPU utilization (IOAccelerator) | ~28 points above the system baseline |

**How to read the GPU numbers.** At 30 FPS the GPU lowers its clock to match the load, so live milliseconds measure work divided by a variable clock, not work. Removing 21% of the pixels did not change the live figure. Throughput with the GPU kept busy (frames in flight, full clock) scales with the work and repeats to about 2%; Phase 2 is measured that way from milestone 2.7. Both figures are well within the frame: 30.0 FPS has held in every live run. See `DEVELOPMENT_LOG.md` (2.7) and TD-017.

## Documentation

- `ARCHITECTURE.md`: the modules and how data flows between them
- `TECHNICAL_DECISIONS.md`: the decisions made, with the alternatives considered
- `DEVELOPMENT_LOG.md`: progress by milestone, measurements and known issues
