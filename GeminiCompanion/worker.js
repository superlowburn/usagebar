const syncURL = "https://antigravity.google.com/remote?settingsOpen=true&settingsScreen=Models&usagebarSync=1";

async function syncTab() {
  const tabs = await chrome.tabs.query({ url: "https://antigravity.google.com/remote?*usagebarSync=1*" });
  return tabs.find(tab => tab.url === syncURL && !tab.incognito);
}

async function start(show) {
  const tab = await syncTab();
  if (!tab) {
    await chrome.tabs.create({ url: syncURL, pinned: true, active: show });
  } else if (show) {
    await chrome.tabs.update(tab.id, { active: true });
  }
  await chrome.alarms.create("sync", { periodInMinutes: 1 });
}

chrome.runtime.onInstalled.addListener(() => start(false));
chrome.runtime.onStartup.addListener(() => start(false));
chrome.action.onClicked.addListener(() => start(true));
chrome.alarms.onAlarm.addListener(async alarm => {
  if (alarm.name !== "sync") return;
  const tab = await syncTab();
  if (!tab || tab.active || !tab.pinned || tab.status !== "complete") return;
  if (tab.discarded) await chrome.tabs.reload(tab.id);
  else await chrome.tabs.sendMessage(tab.id, "refresh").catch(() => {});
});

chrome.runtime.onMessage.addListener(async (message, sender) => {
  if (sender.url !== syncURL || sender.frameId !== 0 || sender.tab?.incognito || !message.windows) return;
  const response = await chrome.runtime.sendNativeMessage("dev.usagebar.gemini", message).catch(() => null);
  await chrome.action.setBadgeText({ text: response?.ok ? "" : "!" });
  await chrome.action.setTitle({ title: response?.ok
    ? "Gemini synced · " + new Date().toLocaleTimeString()
    : "Open UsageBar → Settings → Providers → Set up Chrome companion" });
});
