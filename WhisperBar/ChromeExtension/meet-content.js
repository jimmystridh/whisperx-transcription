const HEARTBEAT_MILLISECONDS = 2000;
const MEETING_CODE = /^\/([a-z]{3}-[a-z]{4}-[a-z]{3})(?:$|[/?#])/;
const MICROPHONE_ICONS = new Set(["mic", "mic_off", "mic_none"]);
const LEAVE_CALL_ICON = "call_end";

let microphone = null;
let meetingCode = null;
let hasJoined = false;
let lastSentState = "";
let scheduledCheck = null;

const iconNames = (element) =>
  [...element.querySelectorAll("*")]
    .filter((child) => child.childElementCount === 0)
    .map((child) => (child.textContent || "").trim())
    .filter(Boolean);

const microphoneButton = () =>
  [...document.querySelectorAll("[data-is-muted]")].find((element) =>
    iconNames(element).some((name) => MICROPHONE_ICONS.has(name)),
  ) ?? document.querySelector('[data-is-muted][jsname="hw0c9"]');

const isInCall = () =>
  [...document.querySelectorAll("button, [role=button]")].some((element) =>
    iconNames(element).includes(LEAVE_CALL_ICON),
  ) || document.querySelector('[jsname="CQylAd"]') !== null;

const currentState = () => {
  const code = location.pathname.match(MEETING_CODE)?.[1] ?? null;
  if (code !== meetingCode) {
    meetingCode = code;
    hasJoined = false;
  }
  const inCall = isInCall();
  hasJoined ||= inCall;
  const button = microphoneButton();
  return {
    version: 1,
    meetingCode,
    title: document.title,
    inCall,
    hasJoined,
    microphoneMuted: button ? button.getAttribute("data-is-muted") === "true" : null,
    microphone,
  };
};

const send = (force) => {
  const state = currentState();
  if (!state.meetingCode) return;
  const serialized = JSON.stringify(state);
  if (!force && serialized === lastSentState) return;
  lastSentState = serialized;
  try {
    chrome.runtime.sendMessage({ type: "meet-state", state }).catch(() => {});
  } catch {
    // The extension was reloaded; this page keeps the stale script until it reloads.
  }
};

const scheduleCheck = () => {
  if (scheduledCheck !== null) return;
  scheduledCheck = setTimeout(() => {
    scheduledCheck = null;
    send(false);
  }, 250);
};

window.addEventListener("message", (event) => {
  if (event.source !== window || event.data?.whisperBar !== "microphone") return;
  microphone = event.data.microphone;
  scheduleCheck();
});

const startObserving = () => {
  new MutationObserver(scheduleCheck).observe(document.documentElement, {
    subtree: true,
    childList: true,
    attributes: true,
    attributeFilter: ["data-is-muted"],
  });
  window.postMessage({ whisperBar: "microphone-request" }, "/");
  setInterval(() => send(true), HEARTBEAT_MILLISECONDS);
  send(true);
};

if (document.documentElement) {
  startObserving();
} else {
  document.addEventListener("DOMContentLoaded", startObserving, { once: true });
}
