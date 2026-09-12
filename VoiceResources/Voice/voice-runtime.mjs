const UINT64_MAX = "18446744073709551615";
const MAX_MESSAGE_BYTES = 272 * 1024;
const MAX_CONTROL_TEXT = 8 * 1024;

function isGeneration(value) {
  return typeof value === "string" && /^(0|[1-9][0-9]*)$/.test(value)
    && (value.length < UINT64_MAX.length || (value.length === UINT64_MAX.length && value <= UINT64_MAX));
}

function abortError() {
  const error = new Error("Voice operation cancelled.");
  error.name = "AbortError";
  return error;
}

function stopTracks(tracks) {
  for (const track of tracks) {
    try { track.enabled = false; track.stop(); } catch { /* Browser cleanup is best effort. */ }
  }
}

function failureMessage(error, fallback) {
  if (error?.name === "NotAllowedError") return "Microphone access was denied.";
  if (error?.name === "NotFoundError") return "No microphone is available.";
  return fallback;
}

function createVoiceRuntime({ adapter, emit }) {
  let active = null;

  function isCurrent(generation) {
    return active !== null && active.generation === generation;
  }

  function mayUseMedia(generation) {
    return isCurrent(generation) && !active.mediaStopped;
  }

  function emitBounded(message) {
    const serialized = JSON.stringify(message);
    if (serialized.length > MAX_MESSAGE_BYTES) return;
    for (const value of Object.values(message)) {
      if (typeof value === "string" && (value.length > MAX_CONTROL_TEXT || /[\u0000-\u001f\u007f]/.test(value))) return;
    }
    emit(message);
  }

  function emitFailure(record, operation, error, fallback) {
    const name = typeof error?.name === "string" && /^[A-Za-z0-9_.-]{1,128}$/.test(error.name) ? error.name : undefined;
    emitBounded({ generation: record.generation, type: "failure", operation, message: failureMessage(error, fallback), ...(name ? { name } : {}) });
  }

  function removeAll(cleanups) {
    for (const cleanup of cleanups.splice(0)) cleanup();
  }

  function cancel(record) {
    if (record.cancelled) return;
    record.cancelled = true;
    removeAll(record.operationCleanups);
    record.cancelReject(abortError());
  }

  async function awaitOperation(record, promise) {
    const value = await Promise.race([Promise.resolve(promise), record.cancelPromise]);
    if (!mayUseMedia(record.generation)) throw abortError();
    return value;
  }

  function releaseMedia(record, announce) {
    if (record.mediaStopped) return;
    record.mediaStopped = true;
    cancel(record);
    stopRecordTracks(record, new Set([...record.acquiredTracks, ...record.localTracks, ...record.remoteTracks]));
    record.remoteTracks.clear();
    try { adapter.audioElement.pause(); } catch { /* Best effort playback cleanup. */ }
    try { adapter.audioElement.srcObject = null; } catch { /* Best effort playback cleanup. */ }
    if (announce && !record.captureStopped) {
      record.captureStopped = true;
      emitBounded({ generation: record.generation, type: "captureStopped" });
    }
  }

  function closeRecord(record) {
    releaseMedia(record, record.captureStarted);
    removeAll(record.handlerCleanups);
    try { record.channel?.close(); } catch { /* Browser close is best effort. */ }
    try { record.peer?.close(); } catch { /* Browser close is best effort. */ }
    if (active === record) active = null;
  }

  function stopRecordTracks(record, tracks) {
    for (const track of tracks) {
      if (record.stoppedTracks.has(track)) continue;
      record.stoppedTracks.add(track);
      stopTracks([track]);
    }
  }

  function listen(record, target, type, listener, operations = false) {
    target.addEventListener(type, listener);
    const cleanup = () => target.removeEventListener(type, listener);
    (operations ? record.operationCleanups : record.handlerCleanups).push(cleanup);
    return cleanup;
  }

  async function waitForIce(record) {
    const peer = record.peer;
    if (peer.iceConnectionState === "failed" || peer.connectionState === "failed") throw new Error("Peer connection failed.");
    if (peer.iceGatheringState === "complete") return;
    const iceWait = new Promise((resolve, reject) => {
      const settle = (callback, value) => {
        removeAll(record.operationCleanups);
        callback(value);
      };
      const gathered = () => {
        if (peer.iceGatheringState === "complete") settle(resolve);
      };
      const failed = () => {
        if (peer.iceConnectionState === "failed" || peer.connectionState === "failed") settle(reject, new Error("Peer connection failed."));
      };
      listen(record, peer, "icegatheringstatechange", gathered, true);
      listen(record, peer, "iceconnectionstatechange", failed, true);
      listen(record, peer, "connectionstatechange", failed, true);
      if (record.cancelled) settle(reject, abortError());
    });
    await Promise.race([iceWait, record.cancelPromise]);
    if (!mayUseMedia(record.generation)) throw abortError();
  }

  function installPeerHandlers(record) {
    const { peer, generation } = record;
    listen(record, peer, "connectionstatechange", () => {
      if (!isCurrent(generation)) return;
      const state = peer.connectionState;
      if (["connecting", "connected", "disconnected", "failed", "closed"].includes(state)) {
        emitBounded({ generation, type: "peerState", state });
      }
    });
    listen(record, peer, "track", (event) => {
      const streams = Array.isArray(event.streams) ? event.streams : [];
      const tracks = new Set([event.track, ...streams.flatMap((stream) => stream.getTracks())].filter(Boolean));
      if (!mayUseMedia(generation)) {
        stopTracks(tracks);
        return;
      }
      const audioTracks = [...tracks].filter((track) => track.kind === "audio" && track.readyState !== "ended");
      stopRecordTracks(record, [...tracks].filter((track) => track.kind !== "audio"));
      if (audioTracks.length === 0) return;
      for (const track of audioTracks) record.remoteTracks.add(track);
      const stream = streams[0] ?? adapter.createMediaStream(audioTracks);
      try {
        adapter.audioElement.srcObject = stream;
        Promise.resolve(adapter.audioElement.play()).catch((error) => {
          if (mayUseMedia(generation)) emitFailure(record, "playback", error, "Audio playback failed.");
        });
      } catch (error) {
        emitFailure(record, "playback", error, "Audio playback failed.");
      }
    });
  }

  async function start(generation) {
    if (!isGeneration(generation)) throw new TypeError("Generation must be a canonical UInt64 decimal string.");
    if (active !== null) throw new Error("A voice runtime is already active.");
    let cancelReject;
    const cancelPromise = new Promise((_, reject) => { cancelReject = reject; });
    cancelPromise.catch(() => {});
    const record = {
      generation, mediaStopped: false, cancelled: false, cancelPromise, cancelReject,
      localTracks: [], acquiredTracks: [], remoteTracks: new Set(), stoppedTracks: new Set(), operationCleanups: [], handlerCleanups: [],
      captureStarted: false, captureStopped: false, peer: null, channel: null,
    };
    active = record;
    let stream = null;
    try {
      let permission;
      try { permission = Promise.resolve(adapter.getUserMedia({ audio: true })); }
      catch (error) { throw error; }
      permission.then((returnedStream) => {
        if (!mayUseMedia(generation)) stopTracks(returnedStream.getTracks());
      }, () => {});
      stream = await awaitOperation(record, permission);
      const tracks = stream.getTracks();
      record.acquiredTracks = tracks;
      const audioTracks = tracks.filter((track) => track.kind === "audio" && track.readyState !== "ended");
      stopRecordTracks(record, tracks.filter((track) => track.kind !== "audio"));
      if (audioTracks.length === 0) throw new Error("No live audio track.");
      record.localTracks = audioTracks;
      for (const track of audioTracks) {
        const ended = () => {
          if (mayUseMedia(generation) && !record.localTrackFailed) {
            record.localTrackFailed = true;
            emitFailure(record, "media", null, "Media operation failed.");
          }
        };
        listen(record, track, "ended", ended);
      }
      emitBounded({ generation, type: "captureStarted" });
      record.captureStarted = true;
      record.peer = adapter.createPeerConnection();
      for (const track of audioTracks) record.peer.addTrack(track, stream);
      record.channel = record.peer.createDataChannel("oai-events");
      listen(record, record.channel, "message", () => {});
      installPeerHandlers(record);
      const offer = await awaitOperation(record, record.peer.createOffer());
      await awaitOperation(record, record.peer.setLocalDescription(offer));
      await waitForIce(record);
      if (!mayUseMedia(generation)) throw abortError();
      return { sdp: record.peer.localDescription.sdp };
    } catch (error) {
      const cancelled = error?.name === "AbortError" || !isCurrent(generation) || record.mediaStopped;
      if (!cancelled) emitFailure(record, stream ? "offer" : "media", error, stream ? "Voice offer creation failed." : "Media operation failed.");
      if (!cancelled) closeRecord(record);
      throw error;
    }
  }

  async function applyAnswer(generation, sdp) {
    if (!isCurrent(generation) || active.mediaStopped) throw abortError();
    if (typeof sdp !== "string") throw new TypeError("Answer SDP must be a string.");
    return await awaitOperation(active, active.peer.setRemoteDescription({ type: "answer", sdp }));
  }

  function setMuted(generation, muted) {
    if (!mayUseMedia(generation)) return;
    for (const track of active.localTracks) track.enabled = !muted;
  }

  function stopMedia(generation) {
    if (!isCurrent(generation)) return;
    releaseMedia(active, true);
  }

  function closeTransport(generation) {
    if (!isCurrent(generation)) return;
    closeRecord(active);
  }

  return Object.freeze({ start, applyAnswer, setMuted, stopMedia, closeTransport });
}

globalThis.createVoiceRuntime = createVoiceRuntime;

function installBrowserBridge() {
  const handler =
    globalThis.webkit?.messageHandlers?.desktopPetVoice;
  const audioElement = globalThis.document?.getElementById(
    "remote-audio",
  );
  if (!handler || !audioElement) return;

  const runtime = createVoiceRuntime({
    adapter: {
      getUserMedia: (constraints) =>
        navigator.mediaDevices.getUserMedia(constraints),
      createPeerConnection: () => new RTCPeerConnection(),
      createMediaStream: (tracks) => new MediaStream(tracks),
      audioElement,
    },
    emit: (message) => handler.postMessage(message),
  });

  globalThis.desktopPetVoice = Object.freeze({
    start: (generation) => runtime.start(generation),
    applyAnswer: (generation, sdp) =>
      runtime.applyAnswer(generation, sdp),
    setMuted: (generation, muted) =>
      runtime.setMuted(generation, muted),
    stopMedia: (generation) => runtime.stopMedia(generation),
    closeTransport: (generation) =>
      runtime.closeTransport(generation),
  });
}

installBrowserBridge();
