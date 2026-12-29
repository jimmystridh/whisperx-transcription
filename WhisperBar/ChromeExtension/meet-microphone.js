(() => {
  const devices = navigator.mediaDevices;
  if (!devices?.getUserMedia || window.__whisperBarMicrophoneHook) return;
  window.__whisperBarMicrophoneHook = true;

  const capturedTracks = new Set();

  const publish = () => {
    const current = [...capturedTracks].filter((track) => track.readyState === "live").at(-1);
    window.postMessage(
      {
        whisperBar: "microphone",
        microphone: current
          ? { label: current.label, deviceId: current.getSettings().deviceId ?? "" }
          : null,
      },
      "/",
    );
  };

  const forget = (track) => {
    if (capturedTracks.delete(track)) publish();
  };

  const getUserMedia = devices.getUserMedia.bind(devices);
  devices.getUserMedia = async (constraints) => {
    const stream = await getUserMedia(constraints);
    for (const track of stream.getAudioTracks()) {
      capturedTracks.add(track);
      track.addEventListener("ended", () => forget(track));
    }
    publish();
    return stream;
  };

  const stop = MediaStreamTrack.prototype.stop;
  MediaStreamTrack.prototype.stop = function () {
    const result = stop.call(this);
    forget(this);
    return result;
  };

  window.addEventListener("message", (event) => {
    if (event.source === window && event.data?.whisperBar === "microphone-request") publish();
  });
})();
