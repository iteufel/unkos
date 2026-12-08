const channel = window.webkit.messageHandlers.unkernelDesktop;
const canvas = document.querySelector("canvas");
let worker;
let context;

window.sendToDesktop = function (message) {
    if (message.type !== "start") {
        worker?.postMessage(message);
        return;
    }
    worker = new Worker(new URL("./desktop.js", import.meta.url), { type: "module" });
    worker.addEventListener("message", ({ data }) => {
        if (data.type === "frame") {
            const { pixels } = data;
            if (canvas.width !== pixels.width) canvas.width = pixels.width;
            if (canvas.height !== pixels.height) canvas.height = pixels.height;
            context.putImageData(pixels, 0, 0);
            worker.postMessage({ type: "frameDrawn" });
        } else {
            if (data.type === "finished") worker.terminate();
            channel.postMessage(data);
        }
    });
    worker.addEventListener("error", event => {
        worker.terminate();
        channel.postMessage({ type: "status", stage: "failed", detail: event.message || "The WebKit worker stopped" });
        channel.postMessage({ type: "finished" });
    });
    const display = canvas.transferControlToOffscreen?.();
    if (display) worker.postMessage({ ...message, canvas: display }, [display]);
    else {
        context = canvas.getContext("2d", { alpha: false });
        worker.postMessage(message);
    }
};

// A handle keeps the object in its originating JavaScript world. Swift receives
// only the result of reading the object back through the same page.
let diagnosticGPU;
window.checkDesktopHandles = async function () {
    const memory = new WebAssembly.Memory({ initial: 1, maximum: 1, shared: true });
    Atomics.store(new Int32Array(memory.buffer), 0, 0x1234);
    const handles = {
        memory: window.webkit.createJSHandle(memory),
        shared: window.webkit.createJSHandle(memory.buffer),
    };
    try {
        const adapter = await navigator.gpu?.requestAdapter({ powerPreference: "high-performance" });
        if (adapter && !adapter.info?.isFallbackAdapter) {
            diagnosticGPU = await adapter.requestDevice();
            const buffer = diagnosticGPU.createBuffer({
                size: 4, usage: GPUBufferUsage.MAP_READ | GPUBufferUsage.COPY_DST,
            });
            diagnosticGPU.queue.writeBuffer(buffer, 0, new Uint32Array([0x13572468]));
            await buffer.mapAsync(GPUMapMode.READ);
            handles.gpu = window.webkit.createJSHandle(buffer);
        }
    } catch (error) {
        diagnosticGPU?.destroy();
        diagnosticGPU = undefined;
        channel.postMessage({ type: "log", message: "GPUBuffer handle check: " + error.message + "\n" });
    }
    return handles;
};

window.inspectDesktopHandles = function (memory, shared, gpu) {
    const memoryPassed = memory instanceof WebAssembly.Memory && memory.buffer === shared &&
        Atomics.load(new Int32Array(shared), 0) === 0x1234;
    const gpuPassed = gpu != null && new Uint32Array(gpu.getMappedRange())[0] === 0x13572468;
    gpu?.destroy();
    diagnosticGPU?.destroy();
    diagnosticGPU = undefined;
    return { memory: memoryPassed, gpu: gpuPassed };
};

channel.postMessage({ type: "ready" });
