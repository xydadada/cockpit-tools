import "./auth-worker.mjs";

// The setup page can reach the native host even when Edge is still running
// an old worker. Prove the sign-in module loaded without opening a login port.
chrome.runtime.onMessage.addListener((request, sender, respond) => {
  if (request?.action !== "autofill_status" || sender.id !== chrome.runtime.id ||
      sender.url !== chrome.runtime.getURL("setup.html")) return false;
  respond({ script: self.location.href, version: chrome.runtime.getManifest().version });
  return false;
});

chrome.runtime.onInstalled.addListener(({ reason }) => {
  if (reason === "install") chrome.runtime.openOptionsPage();
});
