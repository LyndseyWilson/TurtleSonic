# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [0.8.4] - 2026-11-29

### Fixed

- The input and output dropdowns no longer close the moment they open. The app now becomes active as soon as the popover opens, instead of finishing activating on your first click, which cancelled the open menu.

### Changed

- With Logging turned on, the log now also records when menus start and stop tracking and when the app or its windows gain or lose focus. This is to track down the input/output dropdown closing right after it opens.

## [0.8.3] - 2026-11-29

### Changed

- With Logging turned on, the log now records when the menu bar popover opens and why it closes. This is to track down the input/output dropdown closing right after you open it.

## [0.8.2] - 2026-11-28

### Changed

- The menu bar icon is 20% smaller. It's rendered from `TurtleSonic.svg` at its exact size, with the waveform bars aligned to whole pixels so they stay sharp.

## [0.8.1] - 2026-11-28

### Changed

- The app icon and menu bar icon are now generated from the new `TurtleSonic.svg` artwork. Both keep exactly the size and position they had before.

## [0.8.0] - 2026-11-28

### Added

- **Start at Login** switch in the right-click menu. It adds or removes TurtleSonic from the system's Login Items, and always shows the real current state (so it stays correct if you change it in System Settings > General > Login Items). If macOS needs your approval, System Settings opens to the Login Items page.

### Fixed

- The right-click menu's switches now always show the system accent color when on. They were the system's own switch, which turns gray whenever its window isn't active (always the case in a menu), so the color showed only sometimes.

### Changed

- The release workflow now creates a **draft** GitHub Release instead of publishing one. Review it under Releases, then press Publish (which also creates the tag) or delete it. A version that already has a published release or a draft is not rebuilt. Drafts are never offered by in-app updates. See `RELEASING.md`.

## [0.7.2] - 2026-11-28

### Changed

- Update checking is now connected to the project's GitHub repository, `LyndseyWilson/TurtleSonic`, so **Check for Updates** in the About window is enabled.
- The About window has a **Source Code** link to the repository, next to the license links.
- `RELEASING.md` now describes the real repository and the first-push step (the repo already contains GitHub's initial `LICENSE` commit, which must be fetched and rebased onto first).

## [0.7.1] - 2026-11-28

### Changed

- TurtleSonic is now licensed under exactly the GNU General Public License, version 3 (SPDX `GPL-3.0-only`), not "version 3 or later". The About window, its license notice and the app's copyright line now say so, and no longer offer later GPL versions. The `LICENSE` file is unchanged: it is the standard GPL v3 text.

## [0.7.0] - 2026-11-28

### Added

- **Check for Updates** in the About window. It looks at the GitHub repository's latest release and says whether you are up to date. If a newer version exists, an **Update to x.y.z** button appears (with a link to the release notes); pressing it downloads the release, checks it, replaces the app, and relaunches it.
- The download is checked before anything is replaced: it must come from GitHub over https, match the size GitHub reported, be TurtleSonic with exactly the promised version, have a valid code signature, and (for Developer ID builds) be signed by the same team. If it can't be installed in place (for example, the app's folder isn't writable), the verified new app is shown in Finder instead. If the swap fails, the old version is restored.
- The repository to check is set by `TurtleSonicGitHubRepository` in `Config/TurtleSonic-Info.plist`. It is empty for now, so the buttons are disabled until a repository is configured. See `RELEASING.md`, "In-app updates".

## [0.6.5] - 2026-11-28

### Changed

- The GitHub release workflow now starts the macOS build only for a new version. A small Linux check job reads `MARKETING_VERSION` from the project first; if a release for that version already exists, the workflow ends there instead of building and testing again. It still runs only on pushes to `main` (and manual runs).

## [0.6.4] - 2026-11-28

### Fixed

- The About window still showed the turtle on a gray square. It now draws the turquoise app icon straight from the app's bundled artwork, with its own rounded corners, instead of asking macOS for the running app's icon.

## [0.6.3] - 2026-11-28

### Changed

- The app icon now has a solid turquoise background (a soft gradient from `#2FCFC3` to `#129E98`) behind the white turtle, instead of the turtle sitting on macOS's gray placeholder square. The artwork fills the whole square, so macOS rounds the corners itself.

## [0.6.2] - 2026-11-28

### Changed

- The About window shows just the version (for example "Version 0.6.2"), without the build number in parentheses.

## [0.6.1] - 2026-11-28

### Fixed

- The About window no longer cuts off text. The Third-Party Software sentence was truncated with "…" and the license notice was clipped at the bottom of a small scroll box. The window now sizes itself to fit all of its content, and the notice is shown in full.

## [0.6.0] - 2026-11-28

### Added

- "About TurtleSonic" in the right-click menu opens a window with the app name, version and build, copyright, and license. The version is read from the app itself, so it always matches the release.
- TurtleSonic is now licensed under the GNU General Public License, version 3 or later (GPL-3.0-or-later). The full text is in `LICENSE`, and a copy is bundled in the app; the About window's "View Full License" button opens it.

## [0.5.0] - 2026-11-28

### Added

- Click the speaker icon on Master Volume or the mic icon on Master Mic to mute or unmute the current output or input device. The icon changes to a red "slash" version while muted. It uses the device's own mute switch (the one the system uses), so it stays in sync with System Settings and other apps. Your slider position is unchanged by muting. Devices with no mute switch (some USB mics, HDMI outputs) leave the icon disabled, with a tooltip saying so.

## [0.4.1] - 2026-11-28

### Fixed

- The Master Volume and Master Mic dropdowns no longer list devices the system won't allow as a default, such as the virtual "Microsoft Teams Audio" loopback device (which showed up as a microphone). The lists now match what System Settings shows.

## [0.4.0] - 2026-11-28

### Added

- Master Volume and Master Mic each have a dropdown for choosing the output or input device. Picking one makes it the system default, the same as the Sound pane in System Settings (output also moves the sound-effects device), so no permission is needed. The lists update when devices are plugged in or removed, and follow changes made elsewhere. The dropdown stays usable when the current device has no software volume (e.g. HDMI), so you can switch away from it.

### Changed

- The popover is 60 pt taller (420 pt) to make room for the dropdowns.

## [0.3.3] - 2026-11-28

### Changed

- Tooltips, including the menu bar icon's mic status, now appear after the pointer rests for 1 second instead of 2.

## [0.3.2] - 2026-11-28

### Changed

- The mic-in-use dot now sits just under the turtle's head instead of the icon's top-right corner.
- Hovering the menu bar icon for 2 seconds shows a tooltip, "Microphone in use" or "Microphone not in use". Tooltips elsewhere in the app (such as the hint on a disabled master slider) now also wait 2 seconds.

## [0.3.1] - 2026-11-28

### Fixed

- The menu bar mic-in-use dot now appears and disappears right away. In 0.3.0 it could show up late and never turn off, because Core Audio never sends a change notification for a process's "running input" state. The monitor now wakes on the notifications that are delivered (any audio device or process starting/stopping, plus devices being added or removed) and re-reads the per-process input state each time, with a second check 300 ms later.

## [0.3.0] - 2026-11-28

### Added

- A small green dot appears on the menu bar icon whenever another app is actively using the microphone (for example during a call or recording), and disappears when it stops. It watches Core Audio's per-process "running input" state live (no polling), so it covers any input device, not just the default one. TurtleSonic's own audio is not counted, and no microphone permission is needed.

## [0.2.2] - 2026-11-28

### Fixed

- The 100% tick on the Master Volume and Master Mic sliders was drawn in the middle of the track instead of at the right end. SwiftUI places tick dots evenly by count rather than by value, so these sliders now have a tick at each end (0% and 100%).

### Changed

- Each slider's tick now has a small "100%" label beneath it (and "0%" at the start of the master sliders) so it is clear where 100% lies.

## [0.2.1] - 2026-11-28

### Changed

- Every slider now shows a tick mark at 100%: at the midpoint of each app's volume slider (which goes up to 200%), and at the right end of the Master Volume and Master Mic sliders.

## [0.2.0] - 2026-11-28

### Added

- Master volume and master mic volume sliders in their own section at the top of the popover, between horizontal dividers and above the per-app list. They control the system output volume and the input (microphone) volume of the current default devices, and stay in sync when the volume changes elsewhere (volume keys, System Settings) or the default device changes. A slider is disabled, with a tooltip, when the current device has no software volume control (for example some HDMI outputs).

## [0.1.5] - 2026-11-28

### Fixed

- Rapidly clicking the menu bar icon now opens and closes the popover on every click. Previously a click on the icon while the popover was open closed it and immediately reopened it, and clicks landing during the open/close animation were dropped, so you had to pause between clicks. The popover now toggles instantly (no animation) and handles its own dismissal: clicking another app, clicking the Include/Exclude window, pressing Esc, or switching away from the app all still close it. The right-click menu now also closes the popover instantly instead of mid-animation before it opens.

## [0.1.4] - 2026-11-28

### Fixed

- The Include/Exclude window now lists every app the popover can show. It previously listed only apps found in the standard Applications folders, so apps nested elsewhere or running as agents (for example Rogue Amoeba's "Audio Routing Kit (ARK)", which lives inside a driver bundle) could not be excluded. Every app group resolved from the Core Audio process list is now merged into the window (marked as running, updated live while the window is open), using the same bundle-ID-or-path key as the overrides so an Exclude set there hides the popover row immediately. Apps with only a saved override (e.g. an excluded app that has quit) also stay listed so the choice can be undone, and apps with no bundle at all use their executable path as a consistent key.

### Changed

- Background helpers are no longer auto-listed: apps marked background-only (`LSBackgroundOnly`) and apps inside driver or plug-in bundles (such as `/Library/Audio/Plug-Ins/...`) fall back to "shown after it plays sound" or manual Include. Menu bar agents (`LSUIElement`) are not blocked; only their incidental signals (linked audio libraries, microphone/camera strings, embedded web engine) are ignored, while intent signals (category, web-link handling, WebRTC) and the known-app list still apply. Known apps and Chromium web apps are unaffected.

## [0.1.3] - 2026-11-28

### Changed

- Removed the app icon from the popover header (the "TurtleSonic" title remains).
- The menu bar icon glyph is about 10% smaller (same icon canvas, so the status item keeps its width).

## [0.1.2] - 2026-11-28

### Changed

- The new turtle-with-sound-wave logo now appears everywhere the app shows an icon: the menu bar icon is a template silhouette derived from the logo (`MenuBarIcon`), and the popover header shows the app icon instead of the generic waveform symbol.

## [0.1.1] - 2026-11-28

### Changed

- New app icon: the "TurtleSonic Wave Logo" (centre-cropped to a square, exported at all macOS sizes in `AppIcon.appiconset`).

## [0.1.0] - 2026-11-28

### Added

- Per-app volumes are remembered across closing the app, relaunching TurtleSonic and rebooting. They are saved in `~/Library/Preferences/TurtleSonic/settings.json` (keyed by bundle ID, falling back to the app's path), written debounced while dragging and flushed on quit, and restored when the app next appears with a non-100% saved volume. Returning a slider to 100% removes the saved entry. Older `settings.json` files (which only contained the Logging switch) still load without losing anything.
- "Include / Exclude Apps…" entry in the right-click menu opening a management window: every installed app with an Auto / Include / Exclude selector, search, an All / Running / Overridden filter, running markers, an explanation of what Auto currently does for each app, and "Reset all to Auto". Include always lists a running app; Exclude never lists or adjusts it (and releases any active volume change so the app returns to normal output). Overrides persist in `settings.json` and apply immediately.
- Unit test target (`TurtleSonicTests`, Testing framework) covering capability classification, Mach-O parsing, settings decoding/migration, override resolution and saved-volume restore planning.

### Changed

- Smarter up-front detection of audio-capable apps: browsers (known browsers, installed Chrome web apps, and anything LaunchServices lists as an http/https handler), known messaging/call/media apps, strong App Store categories (social networking, music, video, entertainment, games), embedded WebRTC, audio/video document types and linked audio frameworks now list an app before it has ever made a sound. The "appears once it has actually produced sound, and stays while running" rule is kept as the fallback for every app that cannot be classified.
- Volume restore and tap clean-up now run independently of the popover being open.

## [0.0.3] - 2026-11-28

### Changed

- The popover now lists only apps that can produce sound. Merely being a Core Audio client no longer earns a row: an app is listed once it has run audio output since TurtleSonic launched (and stays listed, with its slider, while paused), or immediately if its bundle declares a music/video/entertainment category (so an already-open, paused Spotify still appears). Helper-process grouping is unchanged.
- The popover and the right-click menu now dismiss when you click elsewhere (desktop, another app's window or menu bar item). The popover activates the app when opened and installs a global mouse-down monitor while shown; opening the menu closes any open popover.

## [0.0.2] - 2026-11-28

### Added

- Menu bar app (`AppDelegate.swift`): `NSStatusItem` with a custom turtle icon; left-click opens a popover list, right-click shows a menu with a "Logging" switch and Quit.
- Live list of apps capable of producing sound (`AudioProcessMonitor.swift`), with helper processes (e.g. Chrome, Discord, Spotify helpers) grouped under their outer `.app` and a green dot while an app is producing sound.
- Per-app volume sliders (`AudioMixerEngine.swift`): Core Audio process taps feeding a private aggregate device, with a smoothed gain per app and rebuild on default-output-device change.
- Optional file logging to `~/Library/Logs/TurtleSonic/TurtleSonic.log` (`FileLogger.swift`, `AppLogger.swift`, `AppSettings.swift`).

### Fixed

- Moving an app's slider no longer mutes the app until TurtleSonic quits. The `NSAudioCaptureUsageDescription` key was never reaching the built Info.plist (Xcode has no `INFOPLIST_KEY_` mapping for it), so macOS never asked for System Audio Recording permission and every tap delivered silence while still muting the app. The key now comes from `Config/TurtleSonic-Info.plist`. Taps are also now private, the mixer reads tap buffers from the trailing input streams (correct for output devices that also have inputs), and an app's tap is destroyed once its slider rests at 100% so it returns to normal, unmuted output.
- The green sound indicator now updates live (and clears when playback stops) instead of only reflecting the state at launch: the HAL does not deliver change notifications for `kAudioProcessPropertyIsRunningOutput`, so TurtleSonic now listens to `kAudioProcessPropertyIsRunning` / `kAudioProcessPropertyDevices` and re-reads the output state.

## [0.0.1] - 2026-08-11

### Added

- Initial project scaffold generated from the standard Xcode SwiftUI App template.
- `TurtleSonicApp.swift` — `@main` App entry point with a single `WindowGroup`.
- `ContentView.swift` — root view.
- `Assets.xcassets` — app icon and accent color placeholders.
