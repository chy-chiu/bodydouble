import { domainFromUrl, domainsMatch } from "./domain.js";

const PROTOCOL_VERSION = 1;
const HOST_NAME = "com.bodydouble.native_host";

let port = null;
let lastActiveTab = null;

function connect() {
  if (port) return;
  port = chrome.runtime.connectNative(HOST_NAME);
  port.onMessage.addListener(handleNativeMessage);
  port.onDisconnect.addListener(() => {
    port = null;
    setTimeout(connect, 1000);
  });
}

function send(message) {
  connect();
  if (!port) return;
  port.postMessage(message);
}

async function publishActiveTab(tabId) {
  let tab;
  try {
    tab = await chrome.tabs.get(tabId);
  } catch {
    return;
  }

  if (!tab.active) return;
  lastActiveTab = {
    window_id: tab.windowId,
    tab_id: tab.id,
    url: tab.url || null,
    domain: domainFromUrl(tab.url || ""),
    title: tab.title || null,
    incognito: Boolean(tab.incognito)
  };

  send({
    type: "active_tab_changed",
    protocol_version: PROTOCOL_VERSION,
    timestamp: new Date().toISOString(),
    ...lastActiveTab
  });
}

async function publishCurrentActiveTab() {
  const [tab] = await chrome.tabs.query({ active: true, currentWindow: true });
  if (tab?.id !== undefined) {
    await publishActiveTab(tab.id);
  }
}

async function closeTab(command) {
  const response = {
    type: "close_tab_result",
    protocol_version: PROTOCOL_VERSION,
    command_id: command.command_id,
    success: false,
    error: null
  };

  try {
    const tab = await chrome.tabs.get(command.tab_id);
    const actualDomain = domainFromUrl(tab.url || "");
    if (!domainsMatch(actualDomain, command.expected_domain)) {
      response.error = "domain_changed";
      send(response);
      return;
    }

    await chrome.tabs.remove(command.tab_id);
    response.success = true;
    send(response);
  } catch (error) {
    response.error = String(error?.message || error);
    send(response);
  }
}

function handleNativeMessage(message) {
  if (!message || message.protocol_version !== PROTOCOL_VERSION) return;
  if (message.type === "close_tab") {
    closeTab(message);
  }
}

chrome.tabs.onActivated.addListener(({ tabId }) => {
  publishActiveTab(tabId);
});

chrome.tabs.onUpdated.addListener((tabId, changeInfo, tab) => {
  if (!tab.active) return;
  if (changeInfo.url || changeInfo.title || changeInfo.status === "complete") {
    publishActiveTab(tabId);
  }
});

chrome.windows.onFocusChanged.addListener(() => {
  publishCurrentActiveTab();
});

connect();
publishCurrentActiveTab();
