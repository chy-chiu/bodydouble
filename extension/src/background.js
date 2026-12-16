import { domainFromUrl, domainsMatch } from "./domain.js";
import {
  READ_AFTER_KEY,
  RecentBlocks,
  STATE_KEY,
  addReadAfter,
  matchFeedRule,
  navigationBlockedMessage,
  needsSweep,
  shouldSaveReadAfter,
  tabsToSweep
} from "./enforcement.js";

const PROTOCOL_VERSION = 1;
const HOST_NAME = "com.bodydouble.native_host";

let port = null;
let lastActiveTab = null;
let enforcementState = null;
const recentBlocks = new RecentBlocks();

// The service worker can restart at any time: reload the cached state before acting on it,
// so enforcement keeps working while the app or native host is down (spec §7.2).
const stateReady = chrome.storage.local.get(STATE_KEY).then((stored) => {
  enforcementState = stored[STATE_KEY] || null;
});

function connect() {
  if (port) return;
  try {
    port = chrome.runtime.connectNative(HOST_NAME);
  } catch {
    port = null;
    setTimeout(connect, 5000);
    return;
  }
  port.onMessage.addListener(handleNativeMessage);
  port.onDisconnect.addListener(() => {
    port = null;
    setTimeout(connect, 1000);
  });
  port.postMessage({
    type: "hello",
    protocol_version: PROTOCOL_VERSION,
    extension_version: chrome.runtime.getManifest().version
  });
  syncReadAfter();
}

function send(message) {
  connect();
  if (!port) return false;
  try {
    port.postMessage(message);
    return true;
  } catch {
    return false;
  }
}

// ---- Feed enforcement ----

async function enforce(tab, url, trigger) {
  await stateReady;
  if (!tab || tab.id === undefined || !url) return;
  const rule = matchFeedRule(enforcementState, url);
  if (!rule) return;
  if (recentBlocks.seen(tab.id, url)) return;

  const save = shouldSaveReadAfter(url, enforcementState);
  if (save) await saveReadAfter(url, tab);

  try {
    await chrome.tabs.remove(tab.id);
  } catch {
    // The tab may already be gone; still report the attempt.
  }
  send(navigationBlockedMessage({ tab, url, rule, savedToReadAfter: save, trigger }));
}

async function saveReadAfter(url, tab) {
  const stored = await chrome.storage.local.get(READ_AFTER_KEY);
  const item = {
    url,
    title: tab.title || null,
    domain: domainFromUrl(url) || "",
    saved_at: new Date().toISOString(),
    synced: false
  };
  await chrome.storage.local.set({ [READ_AFTER_KEY]: addReadAfter(stored[READ_AFTER_KEY], item) });
}

/** Sends read-after items saved while the app was unreachable. No strike: trigger "sync". */
async function syncReadAfter() {
  const stored = await chrome.storage.local.get(READ_AFTER_KEY);
  const list = stored[READ_AFTER_KEY] || [];
  if (!port || !list.some((item) => !item.synced)) return;
  const updated = list.map((item) => {
    if (item.synced) return item;
    const sent = send(navigationBlockedMessage({
      tab: { id: -1, title: item.title },
      url: item.url,
      rule: null,
      savedToReadAfter: true,
      trigger: "sync",
      now: new Date(item.saved_at)
    }));
    return sent ? { ...item, synced: true } : item;
  });
  await chrome.storage.local.set({ [READ_AFTER_KEY]: updated });
}

async function sweepOpenTabs() {
  const tabs = await chrome.tabs.query({});
  for (const tab of tabsToSweep(enforcementState, tabs)) {
    await enforce(tab, tab.url || tab.pendingUrl, "sweep");
  }
}

async function applyEnforcementState(message) {
  await stateReady;
  const previous = enforcementState;
  enforcementState = message;
  await chrome.storage.local.set({ [STATE_KEY]: message });
  if (needsSweep(previous, message)) {
    await sweepOpenTabs();
  }
}

chrome.webNavigation.onBeforeNavigate.addListener(async (details) => {
  if (details.frameId !== 0 || details.tabId < 0) return;
  let tab;
  try {
    tab = await chrome.tabs.get(details.tabId);
  } catch {
    tab = { id: details.tabId };
  }
  enforce(tab, details.url, "navigation");
});

// Single-page apps (x.com, new reddit) change the URL without a navigation.
chrome.webNavigation.onHistoryStateUpdated.addListener(async (details) => {
  if (details.frameId !== 0 || details.tabId < 0) return;
  try {
    enforce(await chrome.tabs.get(details.tabId), details.url, "navigation");
  } catch {
    // Tab closed in the meantime.
  }
});

// ---- Active tab reporting (v1) ----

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
  const [tab] = await chrome.tabs.query({ active: true, lastFocusedWindow: true });
  if (tab?.id !== undefined) {
    await publishActiveTab(tab.id);
  }
}

// ---- App commands ----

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

async function activateTab(command) {
  const response = {
    type: "activate_tab_result",
    protocol_version: PROTOCOL_VERSION,
    command_id: command.command_id,
    success: false,
    error: null
  };
  try {
    const tab = await chrome.tabs.update(command.tab_id, { active: true });
    await chrome.windows.update(command.window_id ?? tab.windowId, { focused: true });
    response.success = true;
  } catch (error) {
    response.error = String(error?.message || error);
  }
  send(response);
}

function handleNativeMessage(message) {
  if (!message || message.protocol_version !== PROTOCOL_VERSION) return;
  switch (message.type) {
    case "close_tab":
      closeTab(message);
      break;
    case "activate_tab":
      activateTab(message);
      break;
    case "enforcement_state":
      applyEnforcementState(message);
      break;
    default:
      break;
  }
}

chrome.tabs.onActivated.addListener(({ tabId }) => {
  publishActiveTab(tabId);
});

chrome.tabs.onUpdated.addListener((tabId, changeInfo, tab) => {
  if (changeInfo.url) {
    enforce(tab, changeInfo.url, "navigation");
  }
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
stateReady.then(() => sweepOpenTabs());
