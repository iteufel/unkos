# Unkernel for iOS

The native iPhone and iPad app runs Arch Linux ARM in a dedicated worker inside one WKWebView. Labwc provides the Wayland desktop with Pixman, the Foot terminal, and a searchable Start menu. The guest ships without Xorg or XWayland.

## Build and run

Use Xcode 27 or later, Bun, and a Docker engine that can run Linux ARM64 containers. Open `UnIOS.xcodeproj` and run the **UnIOS** scheme on iOS or iPadOS 27 or later. A physical device requires a development signing profile.

The build prepares the Unkernel SDK and the guest image under `.runtime/`. To build the image separately, run `Scripts/build-arch-guest.sh`. The builder verifies the dated Arch ARM indexes, package hashes and Arch signatures, builds the pinned `kwvk` ICD with the guest's glibc toolchain, and writes a read-only EROFS image and a package list. [Guest inputs](Guest/arch.lock) · [Unkernel release](https://github.com/pithings/unkernel/releases/tag/v0.3.0-261202-b033dc7)

Tap **Start desktop**. Labwc can boot offline. Use **Shut down** to flush the guest disk. The app preserves the original 32 GiB sparse ext4 backing file. Unkernel keeps the Arch overlay separate from the previous Alpine overlay. Steam's client, library and shader caches live in the Arch user's home on that disk.

Open **Machine options → Guest settings** to choose RAM and vCPUs for the next boot. On new installations the app requests two vCPUs when available. Automatic RAM allocates 1,536 MiB on devices with at least 7 GiB of physical memory and 1,024 MiB on smaller devices. Guest settings also shows the running guest's allocation. The app includes single-CPU and SMP variants of the pinned swap-enabled kernel. The guest formats and activates a 2 GiB sparse scratch disk as `/dev/wdc` on each boot. [Unkernel SMP design](https://github.com/pithings/unkernel/blob/b033dc7b5026b31c3eb8491ccb36559e5f2fc306/.agents/kernel/smp.md)

UnIOS prefers the 64-bit WebAssembly kernel on WebKit builds that support Memory64. Other WebKit builds use the compatible 32-bit kernel. On devices reporting at least 11 GiB of physical memory, the RAM picker offers requests up to 6,144 MiB. Allocations above 4 GiB require Memory64 and sufficient memory in the WebKit content process. If an allocation fails, Unkernel tries smaller sizes. Check **Allocated RAM** in Guest settings for the amount Linux received. After a failed boot, the lower-RAM retry uses the automatic allocation for that boot.

- The wallpaper and bottom taskbar load at startup. **Start** opens the searchable app menu, **Files** opens Thunar, and **Terminal** opens Foot. Tap a running app's taskbar icon to bring it forward or minimize it.
- The desktop has shortcuts for **Terminal** and **Discover**, the default graphical package manager. Discover uses PackageKit to manage packages from the guest's pinned Arch Linux ARM repositories. Its first launch prepares the guest's signing keys.
- Use touch or a paired mouse or trackpad to point, click, drag, and scroll. The native keyboard and machine controls sit above the desktop to leave its taskbar accessible.
- Pair a physical keyboard in iOS Settings. Choose **Guest settings → Keyboard layout** for English (US) QWERTY or German QWERTZ. The **Keyboard** button opens the iOS keyboard when needed.
- Pair a supported Xbox or other extended game controller in iOS Settings. Linux applications receive a gamepad with buttons, both sticks, triggers, and the directional pad. Turn on **Controller desktop navigation** in Guest settings to use arrows, Enter, and Escape for menu navigation.
- **Machine options** includes the boot log, runtime compatibility checks, a Wayland Vulkan cube, audio controls and an ALSA playback test.

Fold iPhone Duo along a horizontal hinge while the guest is running to use tabletop mode. The desktop sits above the hinge and the Linux keyboard and trackpad sit below it. The keyboard follows the active guest layout and supports modifier combinations.

Connect a monitor to move the running desktop to the iOS 27 external display scene. The phone becomes a trackpad. Move with one finger, tap to click, double-tap and hold the second touch to drag, tap with two fingers to right-click, or swipe with two fingers to scroll. Tap **Keyboard** for the on-screen keyboard. The desktop returns to the phone when the display disconnects. The monitor mode preserves the display aspect ratio within a 720p pixel budget. [ExternalNonInteractiveAccessory](https://developer.apple.com/documentation/swiftui/externalnoninteractiveaccessory)

## WebKit runtime

The guest uses Unkernel's AArch64 JIT and WebAssembly shared memory for SMP. Unkernel's built-in Vulkan host processes `kwvk` commands on WebGPU in the same worker. The worker draws desktop frames into the page canvas, and Swift handles the persistent disk, network sockets, audio output and iOS input. The WebView loads its bundled resources and uses range-backed disk I/O over a private loopback origin. [Unkernel graphics API](https://docs.unkernel.dev/sdk/graphics)

Use `VK_DRIVER_FILES=/usr/share/vulkan/icd.d/unios_kwvk.json` for Wayland Vulkan. The Arch-specific ICD lives in `/usr/lib/unios/`. With Labwc, the ICD uses Wayland shared-memory presentation. `WKJSHandle` retains JavaScript objects in their WebKit world and lets Swift invoke JavaScript operations on them. [WKJSHandle](https://developer.apple.com/documentation/webkit/wkjshandle)

## Steam and compatibility

**Steam Big Picture** downloads and verifies Valve's pinned native Linux ARM64 bootstrap, updater libraries and fonts. The pinned bootstrap uses Arch's SDL3 for its first update because Valve's supplied SDL3 lacks a Wayland driver. Offline testing reached the SDL updater and stopped at Steam's requirement to complete the first update online. Valve's Steam Frame stack uses FEX for x86 and x86-64 Linux programs and ARM64 Proton with FEX for Windows games. [Valve's Steam Frame compatibility documentation](https://partner.steamgames.com/doc/steamhardware/steamframe/compatibility) · [FEX upstream](https://github.com/FEX-Emu/FEX)

The **Run compatibility checks** action tests 4 KiB pages, executable AArch64 memory, instruction-cache invalidation, memfd seals, clone3, pidfd_open, unprivileged namespaces, a Bubblewrap container, and a static x86-64 executable under FEX 2612. The debug app accepts `--verify-vulkan` for a 120-frame Wayland cube and `--verify-webkit` for the WebKit handle checks. Both boot with guest networking disabled.
