import assert from "node:assert/strict";
import { setTimeout as tick } from "node:timers/promises";
import test from "node:test";
import { createGuestNetwork } from "../Runtime/guest-network.mjs";

const address = { host: "198.51.100.27", port: 8080 };

function bridge(events = {}) {
    const sent = [];
    const network = createGuestNetwork(message => sent.push(message));
    const socket = network.connect(address, { onDrain() {}, ...events });
    const writes = () => sent.filter(message => message.type === "netSend");
    return { sent, network, socket, writes };
}

test("coalesces TCP writes and sends all bytes before half-close", () => {
    const { sent, network, socket, writes } = bridge();
    const packet = Uint8Array.of(1, 2, 3);
    for (let i = 0; i < 128; i++) socket.write(packet);
    packet.fill(0);
    socket.end();

    assert.equal(writes().length, 2);
    assert.deepEqual(writes().flatMap(message => [...Uint8Array.fromBase64(message.bytes)]),
                     Array.from({ length: 128 }, () => [1, 2, 3]).flat());
    assert.equal(sent.at(-1).action, "end");
    assert.equal(socket.buffered, 384);
    network.receive(1, "drain", undefined, 384);
    assert.equal(socket.buffered, 0);
});

test("flushes a short write without waiting for more data and cancels writes on destroy", async () => {
    const { sent, socket, writes } = bridge();
    socket.write(Uint8Array.of(1));
    socket.write(Uint8Array.of(2));
    await tick(0);
    assert.deepEqual(writes().map(message => message.bytes), ["AQ==", "Ag=="]);
    socket.write(Uint8Array.of(3));
    socket.destroy();
    await tick(0);
    assert.equal(writes().length, 2);
    assert.equal(sent.at(-1).action, "destroy");
});

test("preserves order and receive credit when the guest pauses a TCP flow", () => {
    const received = [];
    const { sent, network, socket } = bridge({
        onData(data) {
            received.push([...data]);
            if (received.length === 1) socket.pause();
        },
        onEnd() { received.push("end"); },
        onClose(error) { assert.equal(error, null); received.push("close"); },
    });

    network.receive(1, "data", "AQ==");
    network.receive(1, "data", "AgM=");
    network.receive(1, "end");
    network.receive(1, "close");
    const reads = () => sent.filter(message => message.action === "received").map(message => message.bytes);

    assert.deepEqual(received, [[1]]);
    assert.deepEqual(reads(), [1]);
    socket.resume();
    assert.deepEqual(received, [[1], [2, 3], "end", "close"]);
    assert.deepEqual(reads(), [1, 2]);
});

test("keeps UDP datagrams separate, including empty datagrams", () => {
    const sent = [];
    const received = [];
    const network = createGuestNetwork(message => sent.push(message));
    const socket = network.udp(address, { onMessage: bytes => received.push([...bytes]) });
    socket.send(new Uint8Array());
    socket.send(Uint8Array.of(7));
    assert.deepEqual(sent.filter(message => message.type === "netSend").map(message => message.bytes), ["", "Bw=="]);
    network.receive(1, "data", "");
    network.receive(1, "data", "CQ==");
    assert.deepEqual(received, [[], [9]]);
    assert.deepEqual(sent.filter(message => message.action === "received").map(message => message.bytes), [0, 1]);
});
