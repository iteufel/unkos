import {
    checkSupport, createKernel, DEFAULT_MEMORY_FALLBACK_MIB, FlushTracker, F_FLUSH, BTN_LEFT, BTN_RIGHT, BTN_MIDDLE, pcmToFloat32,
} from "./web-sdk.mjs";
import { createGuestNetwork } from "./guest-network.mjs";

const send = message => postMessage(message);
const network = createGuestNetwork(send);
const asset = name => new URL(name, import.meta.url);
const diskTransferLimit = 1024 * 1024;
const report = (stage, detail) => send({ type: "status", stage, detail });
const log = message => send({ type: "log", message: message + "\n" });
const logOutput = message => { if (message) send({ type: "log", message }); };
const reportResources = (memoryMiB, cpus) => send({ type: "resources", memoryMiB, cpus });
const finish = () => send({ type: "finished" });

let vm, boot, displayMode, polling, context, image;
let requestedDisplay, resizeTimer;
let resizingDisplay = false;
let shuttingDown = false;
let failure;
let shutdownDetail = "Disk saved";
let didShowFrame = false;
let frameInFlight = false;
let muted = false;
let audioQueued = 0;
let audioPending = 0;

function shellQuote(value) { return "'" + value.replaceAll("'", "'\"'\"'") + "'"; }

async function fetchResource(name, options) {
    const response = await fetch(asset(name), options);
    if (!response.ok) throw new Error(`Could not access ${name} (HTTP ${response.status})`);
    return response;
}

function makeDisk(id, size) {
    const tracker = new FlushTracker();
    async function transfer(writing, offset, views) {
        const length = views.reduce((total, view) => total + view.byteLength, 0);
        const first = offset;
        let viewIndex = 0;
        let viewOffset = 0;
        function copy(buffer) {
            let at = 0;
            while (at < buffer.length) {
                const view = views[viewIndex];
                const count = Math.min(buffer.length - at, view.length - viewOffset);
                if (writing) buffer.set(view.subarray(viewOffset, viewOffset + count), at);
                else view.set(buffer.subarray(at, at + count), viewOffset);
                at += count;
                viewOffset += count;
                if (viewOffset === view.length) {
                    viewIndex++;
                    viewOffset = 0;
                }
            }
        }
        while (offset - first < length) {
            const count = Math.min(length - (offset - first), diskTransferLimit);
            const path = `disk/${id}/${offset}/${count}`;
            if (writing) {
                const buffer = new Uint8Array(count);
                copy(buffer);
                await fetchResource(path, { method: "POST", body: buffer, cache: "no-store" });
            } else {
                const response = await fetchResource(path, { cache: "no-store" });
                const buffer = new Uint8Array(await response.arrayBuffer());
                if (buffer.length !== count) throw new Error("Incomplete guest disk read");
                copy(buffer);
            }
            offset += count;
        }
    }
    return {
        size,
        flags: F_FLUSH,
        read: (offset, views) => transfer(false, offset, views),
        write: (offset, views) => transfer(true, offset, views),
        persistent: id === 1,
        get flushSeq() { return tracker.flushSeq; },
        whenFlushed: after => tracker.whenFlushed(after),
        async flush() {
            const seq = tracker.begin();
            await fetchResource(`disk/${id}/flush`, { method: "POST", cache: "no-store" });
            tracker.done(seq);
        },
    };
}

const gamepads = new Map();

function updateGamepad(id, state) {
    const current = gamepads.get(id);
    if (state === null) {
        if (current) {
            gamepads.delete(id);
            current.queue.length = 0;
            void current.writer?.close().catch(() => {});
        }
        return;
    }
    if (!vm || shuttingDown || state.length !== 9) return;
    if (current) {
        if (current.failed) return;
        const previous = current.queue.at(-1);
        // Keep digital edges in order while coalescing thumbstick and trigger motion.
        if (previous && previous[0] === state[0] && previous[7] === state[7] && previous[8] === state[8]) {
            current.queue[current.queue.length - 1] = state;
        } else {
            if (current.queue.length === 64) current.queue.shift();
            current.queue.push(state);
        }
        void flushGamepad(current);
    } else {
        const gamepad = { queue: [state], writer: null, writing: false, failed: false };
        gamepads.set(id, gamepad);
        void openGamepad(id, gamepad);
    }
}

async function openGamepad(id, gamepad) {
    try {
        const proc = await vm.spawn("/usr/lib/unios/input", [], { user: "root", pty: false });
        gamepad.writer = proc.stdin.getWriter();
        void pipeLog(proc.stderr).catch(() => {});
        if (gamepads.get(id) !== gamepad) await gamepad.writer.close();
        else void flushGamepad(gamepad);
        const result = await proc.ended;
        if (result.code !== 0 && !shuttingDown && gamepads.get(id) === gamepad) {
            log("[input] Virtual gamepad stopped. Reconnect the controller to try again.");
        }
    } catch (error) {
        if (!shuttingDown && gamepads.get(id) === gamepad) log("[input] " + error.message);
    } finally {
        gamepad.writer = null;
        gamepad.failed = true;
        gamepad.queue.length = 0;
    }
}

async function flushGamepad(gamepad) {
    if (!gamepad.writer || gamepad.writing) return;
    gamepad.writing = true;
    try {
        while (gamepad.queue.length) {
            const state = gamepad.queue.shift();
            const packet = new DataView(new ArrayBuffer(18));
            state.forEach((value, index) => packet.setInt16(index * 2, value, true));
            await gamepad.writer.write(new Uint8Array(packet.buffer));
        }
    } catch {
        // The helper reports initialization and I/O errors on stderr.
        gamepad.queue.length = 0;
    } finally {
        gamepad.writing = false;
    }
}

let requestedKeyboardLayout = "us";
let activeKeyboardLayout;
let switchingKeyboardLayout = false;

async function applyKeyboardLayout() {
    if (!vm || !didShowFrame || shuttingDown || switchingKeyboardLayout ||
        activeKeyboardLayout === requestedKeyboardLayout) return;
    const target = requestedKeyboardLayout;
    switchingKeyboardLayout = true;
    try {
        const result = await vm.exec("/bin/sh", ["-c", `
            set -eu
            config=/run/unios/labwc
            printf 'XKB_DEFAULT_LAYOUT=%s\\n' "$1" > "$config/environment.new"
            mv "$config/environment.new" "$config/environment"
            kill -HUP "$(cat "$config/pid")"
        `, "unios", target], { user: "user", timeout: 3500 });
        if (result.exitCode) throw new Error(result.stderr || "Labwc could not change the keyboard layout");
        activeKeyboardLayout = target;
        send({ type: "keyboardLayout", layout: target });
    } catch (error) {
        if (!shuttingDown) log("[input] " + error.message);
    } finally {
        switchingKeyboardLayout = false;
        if (target !== requestedKeyboardLayout) void applyKeyboardLayout();
    }
}

function waylandArgs(...command) {
    return ["-c", `
        export XDG_RUNTIME_DIR=/run/unios XDG_SESSION_TYPE=wayland XDG_CURRENT_DESKTOP=labwc
        export VK_DRIVER_FILES=/usr/share/vulkan/icd.d/unios_kwvk.json LANG=C.UTF-8
        export GDK_BACKEND=wayland GTK_THEME=Adwaita:dark
        if [ -r "$XDG_RUNTIME_DIR/bus-address" ]; then
            export DBUS_SESSION_BUS_ADDRESS="$(cat "$XDG_RUNTIME_DIR/bus-address")"
        fi
        unset DISPLAY
        for attempt in 1 2 3 4 5; do
            for socket in "$XDG_RUNTIME_DIR"/wayland-*; do
                [ -S "$socket" ] || continue
                export WAYLAND_DISPLAY="$(basename "$socket")"
                exec "$@"
            done
            sleep 0.1
        done
        echo "Labwc's Wayland socket is unavailable" >&2
        exit 1
    `, "unios", ...command];
}

function requestDisplaySize(width, height) {
    if (!Number.isInteger(width) || !Number.isInteger(height) || width < 64 || height < 64 ||
        width * height > 940_000) return;
    requestedDisplay = { width, height };
    clearTimeout(resizeTimer);
    resizeTimer = setTimeout(applyDisplaySize, 200);
}

async function applyDisplaySize() {
    if (!vm || !didShowFrame || shuttingDown || resizingDisplay) return;
    const target = requestedDisplay;
    if (displayMode?.width === target.width && displayMode?.height === target.height) return;
    resizingDisplay = true;
    try {
        vm.updateDisplaySize(target);
        const result = await vm.exec("/bin/sh", waylandArgs("/bin/sh", "-c", `
            for attempt in 1 2 3 4 5; do
                wlr-randr --output Virtual-1 --custom-mode "$1@60Hz" && exit 0
                sleep 0.1
            done
            exit 1
        `, "unios", `${target.width}x${target.height}`), { user: "user", timeout: 3500 });
        if (result.exitCode && target === requestedDisplay && !shuttingDown) {
            log(`[display] Labwc could not switch to ${target.width} × ${target.height}: ${result.stderr.trim()}`);
        }
    } catch (error) {
        if (vm && !shuttingDown) log("[display] " + error.message);
    } finally {
        resizingDisplay = false;
        if (target !== requestedDisplay) void applyDisplaySize();
    }
}

function scheduleFrame() {
    polling = setTimeout(() => {
        try { drawFrame(); }
        finally { if (vm) scheduleFrame(); }
    }, 16);
}

function drawFrame() {
    if (!vm || !displayMode || frameInFlight) return;
    const { width, height } = displayMode;
    if (!image || image.width !== width || image.height !== height) image = new ImageData(width, height);
    const frame = vm.frame(image.data);
    if (!frame) return;
    const pixels = frame.data === image.data ? image : new ImageData(frame.data, frame.width, frame.height);
    if (context) {
        if (context.canvas.width !== frame.width) context.canvas.width = frame.width;
        if (context.canvas.height !== frame.height) context.canvas.height = frame.height;
        context.putImageData(pixels, 0, 0);
    } else {
        frameInFlight = true;
        send({ type: "frame", pixels });
    }
    if (!didShowFrame) {
        didShowFrame = true;
        send({ type: "keyboardLayout", layout: activeKeyboardLayout });
        void applyKeyboardLayout();
        report("running", "Labwc · Wayland");
        void applyDisplaySize();
    }
}

async function pipeLog(stream) {
    const reader = stream.getReader();
    const decoder = new TextDecoder();
    try {
        for (;;) {
            const { value, done } = await reader.read();
            if (done) break;
            const text = decoder.decode(value, { stream: true });
            logOutput(text);
            if (text.includes("[desktop] Starting") && !didShowFrame) report("starting", "Starting Labwc");
        }
        logOutput(decoder.decode());
    } finally {
        reader.releaseLock();
    }
}
async function start({
    networkEnabled, memoryMiB, memoryFallbackMiB, cpus, canvas, startMuted,
    displayWidth, displayHeight, keyboardLayout, timeZone,
}) {
    requestedKeyboardLayout = keyboardLayout === "de" ? "de" : "us";
    requestedDisplay = { width: displayWidth, height: displayHeight };
    if (canvas) context = canvas.getContext("2d", { alpha: false });
    muted = startMuted;
    boot = new AbortController();
    const signal = boot.signal;
    if (!crossOriginIsolated || typeof SharedArrayBuffer !== "function" ||
        typeof WebAssembly.Suspending !== "function" || typeof WebAssembly.promising !== "function") {
        throw new Error("The WebKit worker needs shared WebAssembly memory and JS promise integration");
    }
    if (!navigator.gpu) log("[host] WebGPU is unavailable in this WebKit worker");
    report("starting", "Compiling Linux in WebKit");
    const [sizes, script, ...files] = await Promise.all([
        fetchResource("disk-info", { signal }).then(response => response.json()),
        fetchResource("start-desktop.sh", { signal }).then(response => response.text()),
        ...["labwc.xml", "labwc-menu.xml", "start-steam.sh"].map(async name =>
            [name, await fetchResource(name, { signal }).then(response => response.text())]),
    ]);
    if (!sizes[0] || !sizes[1]) throw new Error("The guest disks could not be opened");
    const decoder = new TextDecoder();
    const { memory64: supportsMemory64 } = await checkSupport();
    signal.throwIfAborted();
    if (!supportsMemory64) log("[host] WebKit does not support Memory64. Using the 32-bit WebAssembly kernel.");
    log("[host] Requested " + memoryMiB + " MiB of guest RAM");
    vm = await createKernel({
        kernel: asset(supportsMemory64 ? "unkernel64.wasm" : "unkernel.wasm"),
        distro: asset("archlinuxarm.erofs"),
        disks: sizes.map((size, index) => makeDisk(index + 1, size)),
        memoryMiB,
        memoryFallbackMiB: [...new Set([...memoryFallbackMiB, ...DEFAULT_MEMORY_FALLBACK_MIB])],
        cpus,
        jit: true,
        gpu: true,
        vk: { shaderWasm: asset("kwvk-naga.wasm"), powerPreference: "high-performance" },
        display: requestedDisplay,
        onDisplay: mode => {
            displayMode = mode;
            if (mode) send({ type: "display", width: mode.width, height: mode.height });
        },
        net: networkEnabled ? network : undefined,
        sound: {
            onChunk: ({ data, format, frames }) => {
                if (muted) return 0;
                if (audioPending < format.rate / 3) {
                    const pcm = pcmToFloat32(data, format);
                    const bytes = new Uint8Array(pcm.buffer, pcm.byteOffset, pcm.byteLength);
                    audioPending += frames;
                    send({ type: "audio", rate: format.rate, channels: format.channels, frames, bytes: bytes.toBase64() });
                }
                return audioQueued + audioPending;
            },
        },
        onOutput: bytes => logOutput(decoder.decode(bytes, { stream: true })),
        onProgress: ({ stage, mib, requestedMiB }) => {
            if (stage === "memory" && mib < requestedMiB) {
                log("[host] Could not allocate " + requestedMiB + " MiB of guest RAM. Booting with " + mib + " MiB.");
            }
            if (stage === "instantiate") report("starting", "Booting Arch Linux ARM");
        },
        log: log,
        signal,
    });
    const activeCPUs = vm.stats().cpus;
    reportResources(vm.memoryMiB, activeCPUs);
    const cpuDescription = activeCPUs + (activeCPUs === 1 ? " vCPU" : " vCPUs");
    const requestDescription = activeCPUs === cpus ? "" : " (requested " + cpus + ")";
    log("[host] Started Linux with " + vm.memoryMiB + " MiB RAM and " + cpuDescription + requestDescription);
    log("[host] Kernel memory addressing: " + (vm.memory64 ? "64-bit" : "32-bit") + " WebAssembly");
    vm.exited.then(result => {
        clearTimeout(polling);
        clearTimeout(resizeTimer);
        vm = undefined;
        network.close();
        for (const id of gamepads.keys()) updateGamepad(id, null);
        if (shuttingDown) report("off", shutdownDetail);
        else report("failed", failure || result.reason || "The Linux kernel stopped");
        finish();
    });
    signal.throwIfAborted();
    report("starting", "Preparing the Wayland desktop");
    const install = "mkdir -p /etc/unios && " + files.map(([name, data]) =>
        "printf %s " + shellQuote(data) + " > /etc/unios/" + name + " && ").join("");
    activeKeyboardLayout = requestedKeyboardLayout;
    const guestTimeZone = /^[A-Za-z0-9_+-]+(?:\/[A-Za-z0-9_+-]+)*$/.test(timeZone ?? "") ? timeZone : "Etc/UTC";
    const desktopProcess = await vm.spawn("/bin/sh", ["-c", install + script], {
        pty: false, user: "root",
        env: {
            UNIOS_NETWORK: networkEnabled ? "1" : "0",
            UNIOS_KEYBOARD_LAYOUT: activeKeyboardLayout,
            UNIOS_TIME_ZONE: guestTimeZone,
        },
    });
    scheduleFrame();
    await Promise.all([pipeLog(desktopProcess.stdout), pipeLog(desktopProcess.stderr)]);
    const result = await desktopProcess.ended;
    if (!shuttingDown) {
        failure = "Labwc exited with status " + (result.code ?? result.type) + ". See boot log.";
        report("failed", failure);
        await vm.sync({ timeout: 5000 }).catch(() => {});
        await vm.stop({ reason: "Wayland session ended" });
    }
}

const desktop = {
    async stop() {
        if (shuttingDown) return;
        shuttingDown = true;
        report("stopping", "Shutting down Linux");
        if (!vm) {
            boot?.abort();
            return;
        }
        const timer = setTimeout(async () => {
            shutdownDetail = "Linux stopped after a shutdown timeout";
            await vm.sync({ timeout: 4000 }).catch(error => log(error.message));
            await vm.stop({ reason: "Power off timed out" });
        }, 12000);
        vm.exited.then(() => clearTimeout(timer));
        try {
            await vm.exec("/usr/local/sbin/unios-poweroff", [], { user: "root", timeout: 8000 });
        } catch {}
    },
    resizeDisplay: requestDisplaySize,
    gamepad: updateGamepad,
    keyboardLayout(layout) {
        if (layout !== "us" && layout !== "de") return;
        requestedKeyboardLayout = layout;
        return applyKeyboardLayout();
    },
    type(strokes) {
        const input = vm?.evdev;
        if (!input) return;
        for (const [code, ...modifiers] of strokes) {
            for (const modifier of modifiers) input.key(modifier, true);
            input.key(code, true);
            input.key(code, false);
            for (const modifier of modifiers.reverse()) input.key(modifier, false);
        }
    },
    sync() { vm?.sync({ timeout: 5000 }).catch(error => log(error.message)); },
    pointer(x, y, dx, dy) {
        if (vm?.evdev.tabletOpen) vm.evdev.moveTo(x, y);
        else vm?.evdev.move(dx, dy);
    },
    move(dx, dy) { vm?.evdev.move(dx, dy); },
    button(button, down, relative) {
        const evdev = vm?.evdev;
        const key = [BTN_LEFT, BTN_RIGHT, BTN_MIDDLE][button];
        if (!relative && evdev?.tabletOpen) evdev.tabletButton(key, down);
        else evdev?.button(key, down);
    },
    scroll(lines, relative) {
        const evdev = vm?.evdev;
        if (!relative && evdev?.tabletOpen) evdev.tabletWheel(lines);
        else evdev?.wheel(lines);
    },
    key(code, down) { vm?.evdev.key(code, down); },
    release() { vm?.evdev.releaseAll(); },
    async launch(action) {
        if ((action === "validateVulkan" || action === "validateLifecycle") && vm) {
            try {
                const machine = await vm.exec("/bin/sh", ["-c",
                    "printf 'vCPUs: '; getconf _NPROCESSORS_ONLN; grep '^MemTotal:' /proc/meminfo; " +
                    "if [ -b /dev/wdc ]; then printf 'Swap disk bytes: '; blockdev --getsize64 /dev/wdc; fi; " +
                    "if [ -r /proc/swaps ]; then cat /proc/swaps; else echo 'Kernel swap is unavailable'; fi",
                ], { user: "root" });
                log("[device-check] Guest resources\n" + machine.stdout + machine.stderr);
                const cpuStarted = performance.now();
                const cpuTest = await vm.exec("/bin/sh", ["-c", "seq 100000 | sort -r | wc -l"], { user: "user" });
                if (cpuTest.exitCode === 0 && cpuTest.stdout.trim() === "100000") {
                    log("[device-check] CPU workload completed in " + Math.round(performance.now() - cpuStarted) + " ms");
                }
                const jit = vm.stats().jit;
                log("[device-check] JIT enabled " + jit.enabled + ", blocks compiled " + jit.compiled + ", compile failures " + jit.failed);
                if (action === "validateLifecycle") {
                    const probe = await vm.exec("/usr/lib/unios/runtime-probe", [], { user: "root", timeout: 20000 });
                    log("[device-check] Compatibility probe exit " + probe.exitCode + "\n" + probe.stdout + probe.stderr);
                    const disk = await vm.exec("/bin/sh", ["-c", `
                        probe=/data/unios-webkit-device-check
                        if [ -f "$probe" ]; then
                            grep -Fx unios-webkit "$probe" && rm "$probe" && echo 'Persistent disk read and cleanup passed'
                        else
                            printf '%s\n' unios-webkit > "$probe" && echo 'Persistent disk write passed'
                        fi
                    `], { user: "root" });
                    log("[device-check] Disk probe exit " + disk.exitCode + "\n" + disk.stdout + disk.stderr);
                    try {
                        const audio = await vm.exec("/usr/bin/speaker-test", ["-t", "sine", "-f", "440", "-l", "1"],
                                                    { user: "user", timeout: 10000 });
                        log("[device-check] Audio probe exit " + audio.exitCode + "\n" + audio.stdout + audio.stderr);
                    } finally {
                        await desktop.stop();
                    }
                    return;
                }
                const started = performance.now();
                const before = vm.vk?.stats.renderer?.presents ?? 0;
                const cube = await vm.spawn("/bin/sh", waylandArgs("timeout", "45",
                    "vkcube", "--wsi", "wayland", "--c", "120"), { user: "user", pty: false });
                await Promise.all([pipeLog(cube.stdout), pipeLog(cube.stderr)]);
                const result = await cube.ended;
                const presents = (vm.vk?.stats.renderer?.presents ?? 0) - before;
                log("[device-check] vkcube exit " + (result.code ?? result.type) + " in " +
                    Math.round(performance.now() - started) + " ms (" + presents + " WebGPU presents, including startup)");
            } catch (error) { log("[device-check] " + error.message); }
            return;
        }
        if (action === "compatibility" && vm) {
            try {
                const proc = await vm.spawn("/usr/lib/unios/runtime-probe", [], { pty: false, user: "root" });
                await Promise.all([pipeLog(proc.stdout), pipeLog(proc.stderr)]);
                const result = await proc.ended;
                log("[runtime] Compatibility probe exit " + (result.code ?? result.type));
            } catch (error) { log(error.message); }
            return;
        }
        const commands = {
            terminal: ["foot"],
            launcher: ["unios-app-menu"],
            steam: ["foot", "--hold", "-T", "Steam Big Picture", "/bin/sh", "/etc/unios/start-steam.sh"],
            audio: ["foot", "--hold", "-T", "Audio test", "speaker-test", "-t", "sine", "-f", "440", "-l", "1"],
            vulkan: ["foot", "--hold", "-T", "Vulkan test", "vkcube", "--wsi", "wayland", "--c", "120"],
        };
        if (!vm || !Object.hasOwn(commands, action)) return;
        try {
            const proc = await vm.spawn("/bin/sh", waylandArgs(...commands[action]), { user: "user", pty: false });
            await Promise.all([pipeLog(proc.stdout), pipeLog(proc.stderr)]);
            const result = await proc.ended;
            if (result.code) log(action + " exited with status " + result.code);
        } catch (error) { log(error.message); }
    },

};

addEventListener("message", ({ data }) => {
    switch (data.type) {
    case "start":
        start(data).catch(async error => {
            if (shuttingDown) report("off", "Powered off");
            else { failure = error.message; report("failed", failure); }
            if (vm) await vm.stop({ reason: error.message });
            else finish();
        });
        break;
    case "command":
        if (Object.hasOwn(desktop, data.method)) {
            Promise.resolve(desktop[data.method](...data.args)).catch(error => log(error.message));
        }
        break;
    case "network":
        network.receive(data.id, data.event, data.bytes, data.detail);
        break;
    case "dnsResult":
        network.resolveLookup(data.id, data.addresses, data.error);
        break;
    case "audioQueued":
        audioPending = Math.max(0, audioPending - data.frames);
        audioQueued = data.queued;
        break;
    case "mute":
        muted = data.muted;
        if (muted) audioQueued = 0;
        break;
    case "frameDrawn":
        frameInFlight = false;
        break;
    }
});
