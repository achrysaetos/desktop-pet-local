import assert from "node:assert/strict";
import test from "node:test";

await import("../VoiceResources/Voice/voice-runtime.mjs");
const { createVoiceRuntime } = globalThis;

function deferred() {
  let resolve;
  let reject;
  const promise = new Promise((nextResolve, nextReject) => {
    resolve = nextResolve;
    reject = nextReject;
  });
  return { promise, resolve, reject };
}

async function rejectionSoon(promise) {
  return await Promise.race([
    promise.then(
      () => ({ error: null }),
      (error) => ({ error }),
    ),
    new Promise((resolve) => setTimeout(() => resolve({ timedOut: true }), 25)),
  ]);
}

class FakeTrack {
  constructor(kind = "audio") {
    this.kind = kind;
    this.readyState = "live";
    this.enabled = true;
    this.stopCalls = 0;
    this.listeners = new Map();
  }
  addEventListener(type, listener) { this.listeners.set(type, listener); }
  removeEventListener(type, listener) { if (this.listeners.get(type) === listener) this.listeners.delete(type); }
  stop() { this.stopCalls += 1; this.readyState = "ended"; }
  end() { this.readyState = "ended"; this.listeners.get("ended")?.(); }
}

class FakeStream {
  constructor(tracks) { this.tracks = tracks; }
  getTracks() { return [...this.tracks]; }
  getAudioTracks() { return this.tracks.filter((track) => track.kind === "audio"); }
}

class FakeChannel {
  constructor(label) { this.label = label; this.closeCalls = 0; this.listeners = new Map(); }
  addEventListener(type, listener) { this.listeners.set(type, listener); }
  removeEventListener(type, listener) { if (this.listeners.get(type) === listener) this.listeners.delete(type); }
  receive(data) { this.listeners.get("message")?.({ data }); }
  close() { this.closeCalls += 1; }
}

class FakePeer {
  constructor() {
    this.addedTracks = [];
    this.createdChannels = [];
    this.listeners = new Map();
    this.iceGatheringState = "complete";
    this.iceConnectionState = "connected";
    this.connectionState = "connected";
    this.localDescription = null;
    this.remoteDescriptions = [];
    this.closeCalls = 0;
    this.offer = { promise: Promise.resolve({ type: "offer", sdp: "offer-complete" }) };
    this.answer = { promise: Promise.resolve() };
  }
  addTrack(track, stream) { this.addedTracks.push({ track, stream }); }
  createDataChannel(label) { const channel = new FakeChannel(label); this.createdChannels.push(channel); return channel; }
  addEventListener(type, listener) { this.listeners.set(type, listener); }
  removeEventListener(type, listener) { if (this.listeners.get(type) === listener) this.listeners.delete(type); }
  emit(type, event = {}) { this.listeners.get(type)?.(event); }
  async createOffer() { return this.offer.promise; }
  async setLocalDescription(offer) { this.localDescription = { ...offer }; }
  async setRemoteDescription(description) { this.remoteDescriptions.push(description); return this.answer.promise; }
  close() { this.closeCalls += 1; this.connectionState = "closed"; }
}

function makeRuntime({ stream = new FakeStream([new FakeTrack()]), peer = new FakePeer(), media = null } = {}) {
  const messages = [];
  const audioElement = { srcObject: null, pauseCalls: 0, playCalls: 0, play: async () => { audioElement.playCalls += 1; }, pause: () => { audioElement.pauseCalls += 1; } };
  const adapter = {
    constraints: [],
    getUserMedia: async (constraints) => { adapter.constraints.push(constraints); return media?.promise ?? stream; },
    createPeerConnection: () => peer,
    createMediaStream: (tracks) => new FakeStream(tracks),
    audioElement,
  };
  return { runtime: createVoiceRuntime({ adapter, emit: (message) => messages.push(message) }), adapter, audioElement, messages, peer, stream };
}

test("start captures audio, adds its track, creates oai-events, and returns ICE-complete SDP", async () => {
  const { runtime, adapter, peer } = makeRuntime();
  assert.deepEqual(adapter.constraints, []);
  assert.deepEqual(await runtime.start("7"), { sdp: "offer-complete" });
  assert.deepEqual(adapter.constraints, [{ audio: true }]);
  assert.equal(peer.addedTracks[0].track.kind, "audio");
  assert.equal(peer.createdChannels[0].label, "oai-events");
  assert.equal(peer.localDescription.sdp, "offer-complete");
});

test("generation validation accepts only canonical UInt64 decimal strings", async () => {
  for (const value of ["0", "1", "18446744073709551615"]) {
    const { runtime } = makeRuntime();
    await runtime.start(value);
  }
  for (const value of ["", "01", "+1", "-1", "1.0", "18446744073709551616", 1, null]) {
    const { runtime } = makeRuntime();
    await assert.rejects(runtime.start(value));
  }
});

test("synchronous getUserMedia failure does not orphan cancellation rejection", async () => {
  const { runtime, adapter } = makeRuntime();
  const mediaError = new Error("synchronous media failure");
  adapter.getUserMedia = () => { throw mediaError; };
  await assert.rejects(runtime.start("1"), (error) => error === mediaError);
  await new Promise((resolve) => setImmediate(resolve));
});

test("stale getUserMedia resolution stops every returned track", async () => {
  const media = deferred();
  const track = new FakeTrack();
  const { runtime, messages } = makeRuntime({ media });
  const started = runtime.start("7");
  runtime.stopMedia("7");
  await assert.rejects(started, (error) => error.name === "AbortError");
  media.resolve(new FakeStream([track]));
  await new Promise((resolve) => setImmediate(resolve));
  assert.equal(track.stopCalls, 1);
  assert.equal(messages.some((message) => message.type === "captureStarted"), false);
});

test("applyAnswer installs one structured remote description for the current generation", async () => {
  const { runtime, peer } = makeRuntime();
  await runtime.start("1");
  await runtime.applyAnswer("1", "answer-sdp");
  assert.deepEqual(peer.remoteDescriptions, [{ type: "answer", sdp: "answer-sdp" }]);
  await assert.rejects(runtime.applyAnswer("2", "other"));
  await assert.rejects(runtime.applyAnswer("1", 1));
});

test("mute toggles MediaStreamTrack.enabled at the source", async () => {
  const track = new FakeTrack();
  const { runtime } = makeRuntime({ stream: new FakeStream([track]) });
  await runtime.start("1");
  runtime.setMuted("1", true); assert.equal(track.enabled, false);
  runtime.setMuted("1", false); assert.equal(track.enabled, true);
});

test("remote audio is attached and remote video is stopped", async () => {
  const { runtime, peer, audioElement } = makeRuntime();
  await runtime.start("1");
  const audio = new FakeTrack("audio"); const video = new FakeTrack("video");
  peer.emit("track", { streams: [new FakeStream([audio, video])], track: audio });
  assert.equal(audioElement.srcObject.getAudioTracks()[0], audio);
  assert.equal(audioElement.playCalls, 1); assert.equal(video.stopCalls, 1);
});

test("missing or ended local audio track fails before captureStarted", async () => {
  for (const stream of [new FakeStream([new FakeTrack("video")]), new FakeStream([Object.assign(new FakeTrack(), { readyState: "ended" })])]) {
    const { runtime, messages } = makeRuntime({ stream });
    await assert.rejects(runtime.start("1"));
    assert.equal(messages.some((message) => message.type === "captureStarted"), false);
  }
});

test("local audio track ending emits one media failure", async () => {
  const track = new FakeTrack(); const { runtime, messages } = makeRuntime({ stream: new FakeStream([track]) });
  await runtime.start("1"); track.end(); track.end();
  assert.equal(messages.filter((message) => message.type === "failure" && message.operation === "media").length, 1);
});

test("oai-events messages are discarded without emitting or retaining payloads", async () => {
  const { runtime, peer, messages } = makeRuntime(); await runtime.start("1");
  peer.createdChannels[0].receive('{"secret":"nope"}');
  assert.deepEqual(messages.map(({ type }) => type), ["captureStarted"]);
});

test("oversized and flooded oai-events messages remain unbuffered", async () => {
  const { runtime, peer, messages } = makeRuntime(); await runtime.start("1");
  const channel = peer.createdChannels[0];
  for (let index = 0; index < 400; index += 1) channel.receive("x".repeat(300_000));
  assert.equal(messages.length, 1);
});

test("peer states are generation-bound", async () => {
  const { runtime, peer, messages } = makeRuntime(); await runtime.start("1");
  peer.connectionState = "connecting"; peer.emit("connectionstatechange");
  peer.connectionState = "connected"; peer.emit("connectionstatechange");
  assert.deepEqual(messages.slice(1), [{ generation: "1", type: "peerState", state: "connecting" }, { generation: "1", type: "peerState", state: "connected" }]);
});

test("stopMedia releases capture and playback but retains channel and peer", async () => {
  const track = new FakeTrack(); const { runtime, peer, audioElement } = makeRuntime({ stream: new FakeStream([track]) });
  await runtime.start("1"); runtime.stopMedia("1");
  assert.equal(track.stopCalls, 1); assert.equal(audioElement.srcObject, null); assert.equal(audioElement.pauseCalls, 1);
  assert.equal(peer.createdChannels[0].closeCalls, 0); assert.equal(peer.closeCalls, 0);
});

test("a remote track arriving after stopMedia is stopped without playback", async () => {
  const { runtime, peer, audioElement } = makeRuntime(); await runtime.start("1"); runtime.stopMedia("1");
  const audio = new FakeTrack(); peer.emit("track", { streams: [new FakeStream([audio])], track: audio });
  assert.equal(audio.stopCalls, 1); assert.equal(audioElement.srcObject, null); assert.equal(audioElement.playCalls, 0);
});

test("closeTransport is idempotent and closes channel and peer", async () => {
  const { runtime, peer } = makeRuntime(); await runtime.start("1");
  runtime.closeTransport("1"); runtime.closeTransport("1");
  assert.equal(peer.createdChannels[0].closeCalls, 1); assert.equal(peer.closeCalls, 1);
});

test("stopMedia settles pending permission", async () => {
  const media = deferred(); const { runtime } = makeRuntime({ media });
  const pending = runtime.start("1"); runtime.stopMedia("1");
  await assert.rejects(pending, (error) => error.name === "AbortError");
  media.resolve(new FakeStream([new FakeTrack()]));
});

test("stopMedia settles a pending offer", async () => {
  const offer = deferred(); const peer = new FakePeer(); peer.offer = offer;
  const { runtime } = makeRuntime({ peer });
  const pending = runtime.start("1");
  await new Promise((resolve) => setImmediate(resolve));
  runtime.stopMedia("1");
  await assert.rejects(pending, (error) => error.name === "AbortError");
  offer.resolve({ type: "offer", sdp: "late" });
});

test("stopMedia settles incomplete ICE without a later peer event", async () => {
  const peer = new FakePeer(); peer.iceGatheringState = "gathering";
  const { runtime } = makeRuntime({ peer });
  const pending = runtime.start("1");
  await new Promise((resolve) => setImmediate(resolve));
  runtime.stopMedia("1");
  const outcome = await rejectionSoon(pending);
  assert.equal(outcome.timedOut, undefined);
  assert.equal(outcome.error?.name, "AbortError");
});

test("stopMedia settles a pending applyAnswer", async () => {
  const answer = deferred(); const peer = new FakePeer(); peer.answer = answer;
  const { runtime } = makeRuntime({ peer });
  await runtime.start("1");
  const pending = runtime.applyAnswer("1", "answer-sdp");
  runtime.stopMedia("1");
  await assert.rejects(pending, (error) => error.name === "AbortError");
  answer.resolve();
});

test("every failed start path releases acquired media", async () => {
  const track = new FakeTrack(); const peer = new FakePeer(); peer.offer = { promise: Promise.reject(new Error("no offer")) };
  const { runtime } = makeRuntime({ stream: new FakeStream([track]), peer });
  await assert.rejects(runtime.start("1"));
  assert.equal(track.stopCalls, 1);

  const endedTrack = Object.assign(new FakeTrack(), { readyState: "ended" });
  const ended = makeRuntime({ stream: new FakeStream([endedTrack]) });
  await assert.rejects(ended.runtime.start("2"));
  assert.equal(endedTrack.stopCalls, 1);
});
