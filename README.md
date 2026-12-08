# Unkos (Unkernel for iOS)

[![License: GPL v3](https://img.shields.io/badge/License-GPLv3-blue.svg)](LICENSE)
![Platform: iOS 27+ / iPadOS 27+](https://img.shields.io/badge/Platform-iOS%2027%2B%20%7C%20iPadOS%2027%2B-0a84ff)
![Guest: Arch Linux ARM](https://img.shields.io/badge/Guest-Arch%20Linux%20ARM%20(Wayland)-1793d1)

A native iPhone and iPad app that runs **Arch Linux ARM** in a dedicated worker inside a single `WKWebView` powered by [Unkernel](https://docs.unkernel.dev). **Labwc** provides a Wayland-only desktop with Pixman, the **Foot** terminal, **Thunar** file manager, **KDE Discover** package manager, and a searchable Start menu. The guest ships without Xorg or XWayland.

<p align="center">
  <img src="docs/assets/labwc-desktop.webp" alt="Labwc desktop in the iPhone Duo simulator" width="760">
</p>

## Screenshots

| Tabletop Mode (iPhone Duo) | Guest Settings |
| :---: | :---: |
| <img src="docs/assets/iphone-duo-tabletop.webp" alt="Tabletop mode on iPhone Duo with desktop above the hinge and keyboard and trackpad below" width="320"> | <img src="docs/assets/guest-settings.webp" alt="Guest Settings with RAM and vCPU configuration" width="320"> |

*Captured from the running app in the iPhone Duo simulator.*

## Features

- **Wayland Desktop (Labwc):** Floating translucent taskbar, searchable Start menu, Files (**Thunar**), **Terminal** (**Foot**), running-app switching, and desktop shortcuts for **Terminal** and **Discover**.
- **Package Management:** **KDE Discover** is preconfigured as the default graphical package manager using PackageKit's ALPM backend against the pinned Arch Linux ARM repositories. Its first launch initializes the guest's signing keys.
- **AArch64 JIT, SMP & Memory64:** Runs Unkernel's AArch64 JIT with WebAssembly shared memory for multi-vCPU SMP. Prefers the 64-bit WebAssembly kernel on WebKit builds that support Memory64, with automatic fallback to the compatible 32-bit kernel.
- **Vulkan 1.4 over WebGPU:** Unkernel's built-in Vulkan host translates guest `kwvk` commands onto WebKit's WebGPU in the same worker, using Wayland shared-memory presentation under Labwc.
- **External Monitor Mode:** Connecting an external display moves the running Linux session onto the monitor via iOS 27's [`ExternalNonInteractiveAccessory`](https://developer.apple.com/documentation/swiftui/externalnoninteractiveaccessory) while turning the iPhone into a trackpad and keyboard. Disconnecting returns the live session to the phone.
- **iPhone Duo Tabletop Mode:** Folding an iPhone Duo along a horizontal hinge places the Labwc desktop on the upper half and a QWERTY/QWERTZ Linux keyboard with modifier support and trackpad on the lower half.
- **Offline Boot & Persistent Storage:** Boots offline from a cryptographically verified, read-only EROFS base image layered with a persistent 32 GiB sparse ext4 disk and a 2 GiB sparse scratch disk (`/dev/wdc`) formatted on each boot.
- **Native Hardware Input & Audio:** Supports touch, paired mice/trackpads, iOS and hardware keyboards (US QWERTY and German QWERTZ), paired Xbox/extended game controllers, and ALSA audio output.

## Requirements

- **Xcode 27** or later
- **iOS 27 / iPadOS 27** or later (physical devices require a development signing profile; hinge-aware tabletop layout uses iOS 27.1+)
- **[Bun](https://bun.sh/)**
- **Docker** capable of running `linux/arm64` containers

## Build and Run

```bash
git clone https://github.com/iteufel/unkos.git
cd unkos
open UnIOS.xcodeproj
```

Select the **UnIOS** scheme in Xcode and run it on an iOS/iPadOS 27+ simulator or device.

The Xcode build prepares the Unkernel SDK and the Arch Linux ARM guest image under `.runtime/`. To build the guest image separately:

```bash
./Scripts/build-arch-guest.sh
```

The builder verifies the dated Arch Linux ARM package indexes, SHA-256 package hashes, and Arch GPG signatures, compiles the pinned `kwvk` ICD with the guest's glibc toolchain, and outputs a reproducible read-only EROFS image and package manifest. See [Guest/arch.lock](Guest/arch.lock) and the pinned [Unkernel release (`v0.3.0-261202-b033dc7`)](https://github.com/pithings/unkernel/releases/tag/v0.3.0-261202-b033dc7).

## Usage

### Starting & Stopping

- Tap **Start desktop** to boot Labwc (works offline).
- Use **Shut down** to cleanly flush the guest disk. The app preserves the 32 GiB sparse ext4 backing file across boots and keeps the Arch overlay separate from any previous Alpine overlay. Steam's client, library, and shader caches live in the Arch user's home directory on that disk.

### Guest Settings (RAM, vCPUs & Kernel)

Open **Machine options → Guest settings** to configure RAM and vCPUs for the next boot:

- New installations request **2 vCPUs** when available.
- Automatic RAM allocates **1,536 MiB** on devices with at least 7 GiB of physical memory and **1,024 MiB** on smaller devices.
- On devices reporting at least 11 GiB of physical memory, the RAM picker offers requests up to **6,144 MiB**. Allocations above 4 GiB require WebKit Memory64 support and sufficient memory in the WebKit content process.
- If a requested allocation fails, Unkernel retries with smaller sizes. Check **Allocated RAM** in Guest settings to see how much memory Linux actually received. After a failed boot, the lower-RAM retry falls back to the automatic allocation for that boot.
- Both single-CPU and SMP variants of the pinned swap-enabled kernel are bundled ([Unkernel SMP design](https://github.com/pithings/unkernel/blob/b033dc7b5026b31c3eb8491ccb36559e5f2fc306/.agents/kernel/smp.md)).

### Controls & Display Modes

- **Desktop & Taskbar:** **Start** opens the searchable app menu, **Files** opens Thunar, and **Terminal** opens Foot. Tap a running app's taskbar button to focus or minimize it. Native iPhone controls sit above the desktop so the taskbar stays tappable.
- **Pointer & Keyboard:** Use touch or a paired mouse/trackpad to point, click, drag, and scroll. Pair a hardware keyboard in iOS Settings and choose **Guest settings → Keyboard layout** for English (US) QWERTY or German QWERTZ. Tap **Keyboard** to open the iOS on-screen keyboard.
- **Game Controllers:** Pair a supported Xbox or other extended controller in iOS Settings. Linux applications receive buttons, both sticks, triggers, and the D-pad. Enable **Controller desktop navigation** in Guest settings for arrow, Enter, and Escape menu navigation.
- **Tabletop Mode:** Fold an iPhone Duo horizontally while running to put the desktop above the hinge and the Linux keyboard and trackpad below. Opening the device flat restores full-screen mode.
- **External Monitor:** Connect an external display to move the running desktop to the monitor (aspect ratio preserved within a 720p pixel budget). On the phone trackpad: move with one finger, tap to click, double-tap and hold to drag, two-finger tap to right-click, and two-finger swipe to scroll. Tap **Keyboard** for text entry.
- **Machine Options:** Includes the boot log, runtime compatibility checks, a Wayland Vulkan cube, audio controls, and an ALSA playback test.

## Architecture & Project Structure

The guest runs in a dedicated WebKit worker inside one `WKWebView`, drawing desktop frames into the page canvas while Swift handles persistent storage, networking, audio, and input:

| Path | Purpose |
| :--- | :--- |
| `Sources/UnIOS/` | Native Swift app (`UnIOSApp.swift`), `WKWebView` asset server (`WebKitAssetServer.swift`), runtime controller (`LinuxRuntime.swift`), disk (`NativeDisk.swift`), sockets (`NativeNetwork.swift`), audio (`NativeAudio.swift`), input/controllers (`DesktopSurface.swift`, `GuestKeyboard.swift`, `ExternalControllers.swift`), and Duo tabletop deck (`TabletopDeck.swift`). |
| `Runtime/` | WebKit worker host (`desktop.js`), page bootstrap (`desktop.html`, `desktop-page.js`), and batched TCP/UDP bridge (`guest-network.mjs`). |
| `Guest/` | Reproducible Arch Linux ARM EROFS builder (`arch-image.sh`, `arch.lock`, `ArchBuilder.Dockerfile`), swap-enabled kernel builder (`swap-kernel.sh`), Labwc/Waybar/GTK Start menu configs (`desktop/`), Steam bootstrap (`start-steam.sh`), and compatibility probes (`probes/`). |
| `Scripts/` | Build helper scripts (`build-arch-guest.sh`, `prepare-runtime.sh`, `prepare-swap-kernel.sh`, `copy-runtime.sh`). |
| `Tests/` | Unit tests for the guest networking bridge (`guest-network.test.mjs`). |
| `docs/` | Static project website deployed via GitHub Pages (`.github/workflows/pages.yml`). |

### WebKit Bridge & Vulkan

- **Loopback HTTP & WebKit Messaging:** The `WKWebView` loads bundled resources and performs range-backed persistent disk I/O over a private loopback origin. Network sockets, audio output, and input events cross via WebKit script messages.
- **Vulkan ICD:** Set `VK_DRIVER_FILES=/usr/share/vulkan/icd.d/unios_kwvk.json` for Wayland Vulkan (the Arch-specific ICD lives in `/usr/lib/unios/`). See the [Unkernel Graphics API](https://docs.unkernel.dev/sdk/graphics).
- **`WKJSHandle` Diagnostics:** A separate debug check (`--verify-webkit`) uses [`WKJSHandle`](https://developer.apple.com/documentation/webkit/wkjshandle) to inspect sample shared-memory and GPU objects in the WebKit world.

## Steam & FEX Compatibility

- **Steam Big Picture** downloads and verifies Valve's pinned native Linux ARM64 bootstrap, updater libraries, and fonts, using Arch's SDL3 Wayland driver for the first update (Valve's bundled SDL3 lacks a Wayland driver). Steam requires an internet connection to finish its initial update; Steam Linux Runtime and Proton gameplay remain unverified. See [Valve's Steam Frame compatibility docs](https://partner.steamgames.com/doc/steamhardware/steamframe/compatibility) and [FEX-Emu](https://github.com/FEX-Emu/FEX).
- **Run compatibility checks** validates 4 KiB pages, executable AArch64 memory, instruction-cache invalidation, `memfd` seals, `clone3`, `pidfd_open`, unprivileged namespaces, a minimal Bubblewrap container, and a static x86-64 executable running under FEX 2612.

## Testing & Verification

Run the guest networking regression tests with Node.js:

```bash
node --test Tests/guest-network.test.mjs
```

Debug builds also accept launch arguments (both boot with guest networking disabled):

- `--verify-vulkan` — runs a 120-frame Wayland `vkcube` WebGPU check.
- `--verify-webkit` — runs the `WKJSHandle` diagnostic checks.

## TestFlight

Run the [TestFlight workflow](https://github.com/iteufel/unkos/actions/workflows/testflight.yml) from `main`. With **Sign and upload** turned off, it builds the guest, both kernels, and an unsigned iOS device build. A publish run archives and signs the app, uploads the IPA, and records the build number after Apple processes it.

App Store Connect must have an iOS app for `dev.unkernel.ios` with TestFlight Test Information filled in. The Apple Developer team needs an active App Store provisioning profile for that bundle ID that uses the distribution certificate supplied to CI. The workflow expects a profile named `Unkos App Store` by default.

In GitHub's `testflight` environment, set `APPLE_TEAM_ID`, `APPSTORE_ISSUER_ID`, and `APPSTORE_API_KEY_ID` as variables. Set `UNIOS_PROFILE_NAME` if the profile has a different name. Store the App Store Connect key contents as `APPSTORE_API_PRIVATE_KEY` and the base64-encoded password-protected Apple Distribution `.p12` and its password as `APPSTORE_CERTIFICATES_FILE_BASE64` and `APPSTORE_CERTIFICATES_PASSWORD`.

## Contributing

Issues and pull requests are welcome on [GitHub](https://github.com/iteufel/unkos). Please keep guest image inputs pinned and verifiable in `Guest/arch.lock`, and run `node --test Tests/guest-network.test.mjs` when touching the networking bridge.

## License

Unkos (Unkernel for iOS) is free software licensed under the **GNU General Public License v3.0** — see the [LICENSE](LICENSE) file for details.

Arch Linux ARM, Unkernel, Labwc, KDE Discover, Steam, Vulkan, FEX-Emu, and Apple platforms/trademarks belong to their respective owners.
