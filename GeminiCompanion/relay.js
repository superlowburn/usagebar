let lastReading = Date.now();
window.addEventListener("usagebar-quota", event => {
  if (!Array.isArray(event.detail) || !event.detail.length || event.detail.length > 2) return;
  const windows = event.detail.map(({ hours, remaining, reset }) => ({ hours, remaining, reset }));
  if (!windows.every(window => [5, 168].includes(window.hours) &&
      Number.isFinite(window.remaining) && window.remaining >= 0 && window.remaining <= 1 &&
      (window.reset === null || Number.isFinite(window.reset)))) return;
  lastReading = Date.now();
  chrome.runtime.sendMessage({ windows }).catch(() => {});
});

chrome.runtime.onMessage.addListener(message => {
  if (message === "refresh" && document.hidden && Date.now() - lastReading >= 110000 &&
      new URL(location.href).searchParams.get("usagebarSync") === "1") {
    location.reload();
  }
});
