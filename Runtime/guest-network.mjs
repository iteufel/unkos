const writeBatchSize = 64 * 1024;

export function createGuestNetwork(send) {
    const flows = new Map();
    const lookups = new Map();
    let nextLookup = 0;
    let nextSocket = 0;
    const control = (id, action, bytes = 0) => send({ type: "netControl", id, action, bytes });
    const sendBytes = (id, bytes) => send({ type: "netSend", id, bytes: bytes.toBase64() });

    function flushWrites(id, flow) {
        clearTimeout(flow.writeTimer);
        flow.writeTimer = undefined;
        if (flow.writeLength === 0) return;
        const bytes = flow.writeBuffer.subarray(0, flow.writeLength);
        flow.writeLength = 0;
        sendBytes(id, bytes);
    }

    function open(address, udp, events) {
        const id = ++nextSocket;
        const flow = {
            udp, events, buffered: 0, writeLength: 0, firstWrite: true,
            paused: false, delivering: false, incoming: [],
        };
        flows.set(id, flow);
        send({ type: "netOpen", id, ...address, udp });

        const drop = () => {
            if (!flows.delete(id)) return;
            clearTimeout(flow.writeTimer);
            control(id, "destroy");
        };
        const write = bytes => {
            if (!flows.has(id)) return;
            flow.buffered += bytes.byteLength;
            // UDP packet boundaries and the first TCP request need immediate delivery.
            if (udp || flow.firstWrite) {
                flow.firstWrite = false;
                sendBytes(id, bytes);
                return;
            }
            if (flow.writeLength + bytes.byteLength > writeBatchSize) flushWrites(id, flow);
            if (bytes.byteLength >= writeBatchSize) {
                sendBytes(id, bytes);
                return;
            }
            flow.writeBuffer ??= new Uint8Array(writeBatchSize);
            flow.writeBuffer.set(bytes, flow.writeLength);
            flow.writeLength += bytes.byteLength;
            // Copy packets before the kernel reuses their memory, then send the burst together.
            if (flow.writeTimer === undefined) flow.writeTimer = setTimeout(() => flushWrites(id, flow), 0);
        };
        return udp ? { send: write, close: drop } : {
            write, destroy: drop,
            end() {
                if (!flows.has(id)) return;
                flushWrites(id, flow);
                control(id, "end");
            },
            pause() {
                flow.paused = true;
                control(id, "pause");
            },
            resume() {
                flow.paused = false;
                deliver(id, flow);
                if (flows.has(id) && !flow.paused) control(id, "resume");
            },
            get buffered() { return flow.buffered; },
        };
    }

    function closeFlow(id, flow, error) {
        flows.delete(id);
        clearTimeout(flow.writeTimer);
        flow.events.onClose(error);
    }

    function deliver(id, flow) {
        if (flow.delivering) return;
        flow.delivering = true;
        try {
            // Native reads can already be in flight when the guest applies backpressure.
            while (!flow.paused && flows.has(id) && flow.incoming.length) {
                const { event, data } = flow.incoming.shift();
                if (event === "data") {
                    const bytes = Uint8Array.fromBase64(data);
                    try { (flow.udp ? flow.events.onMessage : flow.events.onData)(bytes); }
                    finally { if (flows.has(id)) control(id, "received", bytes.byteLength); }
                } else if (event === "end") {
                    flow.events.onEnd();
                } else {
                    closeFlow(id, flow, null);
                }
            }
        } finally {
            flow.delivering = false;
        }
    }

    return {
        connect: (address, events) => open(address, false, events),
        udp: (address, events) => open(address, true, events),
        lookup(name) {
            return new Promise((resolve, reject) => {
                const id = ++nextLookup;
                lookups.set(id, { resolve, reject });
                send({ type: "dns", id, name });
            });
        },
        receive(id, event, data, detail) {
            const flow = flows.get(id);
            if (!flow) return;
            if (event === "ready") {
                if (!flow.udp) flow.events.onConnect();
            } else if (event === "drain") {
                flow.buffered = Math.max(0, flow.buffered - detail);
                if (!flow.udp) flow.events.onDrain();
            } else if (event === "close" && detail) {
                closeFlow(id, flow, Object.assign(new Error(detail), { code: detail }));
            } else if (event === "data" || event === "end" || event === "close") {
                flow.incoming.push({ event, data });
                deliver(id, flow);
            }
        },
        resolveLookup(id, addresses, error) {
            const entry = lookups.get(id);
            if (!entry) return;
            lookups.delete(id);
            if (error) entry.reject(Object.assign(new Error(error), { code: error }));
            else entry.resolve(addresses);
        },
        close() {
            for (const [id, flow] of flows) {
                clearTimeout(flow.writeTimer);
                control(id, "destroy");
            }
            flows.clear();
            for (const entry of lookups.values()) entry.reject(new Error("Guest stopped"));
            lookups.clear();
        },
    };
}
