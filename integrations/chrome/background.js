const host = "io.github.chang1o1.maccyzig.context";

chrome.action.onClicked.addListener(async (tab) => {
  if (tab.incognito || !/^https?:\/\//.test(tab.url || "")) return;
  try {
    const [frame] = await chrome.scripting.executeScript({
      target: { tabId: tab.id },
      files: ["hints.js"],
    });
    await chrome.action.setBadgeText({ tabId: tab.id, text: frame.result ? "ON" : "" });
  } catch {
    await chrome.action.setBadgeText({ tabId: tab.id, text: "!" });
  }
});

chrome.runtime.onMessage.addListener((hint, sender) => {
  const tab = sender.tab;
  if (!tab?.active || tab.incognito || sender.frameId !== 0 || sender.id !== chrome.runtime.id) return;
  if (hint?.adapter !== "browser" || new URL(sender.url).hostname !== hint.host) return;
  chrome.runtime.sendNativeMessage(host, hint).then(
    (reply) => chrome.action.setBadgeText({ tabId: tab.id, text: reply?.ok ? "ON" : "?" }),
    () => chrome.action.setBadgeText({ tabId: tab.id, text: "!" })
  ).catch(() => {});
});
