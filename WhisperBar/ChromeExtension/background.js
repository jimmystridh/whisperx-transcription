const WHISPERBAR_ENDPOINT = "http://127.0.0.1:47842/v1/meet";
const MEET_TABS_KEY = "meetTabIds";

const post = async (report) => {
  try {
    const response = await fetch(WHISPERBAR_ENDPOINT, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify(report),
    });
    return response.ok;
  } catch {
    return false;
  }
};

const meetTabIds = async () => new Set((await chrome.storage.session.get(MEET_TABS_KEY))[MEET_TABS_KEY] ?? []);

const rememberMeetTab = async (tabId, isMeetTab) => {
  const tabIds = await meetTabIds();
  if (isMeetTab === tabIds.has(tabId)) return;
  if (isMeetTab) tabIds.add(tabId);
  else tabIds.delete(tabId);
  await chrome.storage.session.set({ [MEET_TABS_KEY]: [...tabIds] });
};

const showStatus = (tabId, reachable, state) => {
  const badge = !reachable ? "OFF" : !state.inCall ? "" : state.microphoneMuted ? "MUTE" : "ON";
  const color = !reachable ? "#8e8e93" : state.microphoneMuted ? "#ff9500" : "#34c759";
  const title = !reachable
    ? "WhisperBar isn't running"
    : state.inCall
      ? `WhisperBar: ${state.microphoneMuted ? "muted" : "recording"} ${state.microphone?.label ?? "default microphone"}`
      : "Connected to WhisperBar";
  chrome.action.setBadgeText({ tabId, text: badge }).catch(() => {});
  chrome.action.setBadgeBackgroundColor({ tabId, color }).catch(() => {});
  chrome.action.setTitle({ tabId, title }).catch(() => {});
};

chrome.runtime.onMessage.addListener((message, sender) => {
  const tabId = sender.tab?.id;
  if (message?.type !== "meet-state" || tabId === undefined) return;
  rememberMeetTab(tabId, true);
  post({ ...message.state, tabId, closed: false }).then((reachable) => showStatus(tabId, reachable, message.state));
});

chrome.tabs.onRemoved.addListener(async (tabId) => {
  if (!(await meetTabIds()).has(tabId)) return;
  await rememberMeetTab(tabId, false);
  await post({
    version: 1,
    tabId,
    meetingCode: null,
    title: "",
    inCall: false,
    hasJoined: false,
    microphoneMuted: null,
    microphone: null,
    closed: true,
  });
});
