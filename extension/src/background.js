import { domainFromUrl, domainsMatch } from "./domain.js";
import {
  READ_AFTER_KEY,
  RecentBlocks,
  STATE_KEY,
  TabHistory,
  pickPreviousTab,
  BUDGET_KEY,
  SiteBudget,
  matchSiteRule,
  enforcementMode,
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

// Tab activation history survives service-worker restarts via storage.session when available.
const HISTORY_KEY = "tab_history";
const historyStore = chrome.storage.session || null;
let tabHistory = new TabHistory();
const historyReady = (historyStore ? historyStore.get(HISTORY_KEY) : Promise.resolve({}))
  .then((stored) => {
    tabHistory = TabHistory.from(stored?.[HISTORY_KEY]);
  })
  .then(seedHistoryFromActiveTabs)
  .catch(() => {});

// Tabs that were already in front before the extension (re)loaded never fired onActivated.
async function seedHistoryFromActiveTabs() {
  const active = await chrome.tabs.query({ active: true });
  for (const tab of active) {
    if (tabHistory.candidates(tab.windowId, -1)[0] !== tab.id) tabHistory.activated(tab.windowId, tab.id);
  }
  saveHistory();
}

function saveHistory() {
  if (historyStore) historyStore.set({ [HISTORY_KEY]: tabHistory.toJSON() }).catch(() => {});
}

/** If the tab is in front, switch to the tab the user was on before, then close it. */
// Tab switches the extension makes itself (returning to the previous tab after a close) are not
// the user opening a site, so they do not count as an open.
let selfActivatedUntil = 0;

async function removeReturningToPrevious(tab) {
  selfActivatedUntil = Date.now() + 3000;
  await historyReady;
  let current = tab;
  try {
    current = await chrome.tabs.get(tab.id);
  } catch {
    // Already gone.
  }
  let target = null;
  if (current?.active) {
    const windowTabs = await chrome.tabs.query({ windowId: current.windowId });
    target = pickPreviousTab(tabHistory.candidates(current.windowId, current.id), windowTabs, current);
    if (target !== null) {
      try {
        await chrome.tabs.update(target, { active: true });
      } catch {
        target = null;
      }
    }
  }
  tabHistory.removed(tab.id);
  saveHistory();
  await chrome.tabs.remove(tab.id);
  // Some browsers pick their own neighbour on close anyway; switch again if so.
  if (target !== null) {
    try {
      const [now] = await chrome.tabs.query({ active: true, windowId: current.windowId });
      if (now && now.id !== target) await chrome.tabs.update(target, { active: true });
    } catch {
      // The window may have closed with its last tab.
    }
  }
}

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

// ---- Site budgets (outside sessions) ----

let budgetQueue = Promise.resolve();

/** Runs `fn(budget)` on the stored budget and saves it; calls are serialised. */
function withBudget(fn) {
  budgetQueue = budgetQueue.then(async () => {
    const stored = await chrome.storage.local.get(BUDGET_KEY);
    const budget = SiteBudget.from(stored[BUDGET_KEY]);
    const result = await fn(budget);
    await chrome.storage.local.set({ [BUDGET_KEY]: budget.toJSON() });
    return result;
  }).catch(() => null);
  return budgetQueue;
}

// What the user is looking at now, for counting minutes: { tabId, rule, since }.
let watching = null;

/** Adds time on the watched site, then closes it if today's minutes ran out. */
async function budgetTick() {
  await stateReady;
  const now = Date.now();
  let focused = null;
  try {
    const idle = chrome.idle ? await chrome.idle.queryState(60) : "active";
    const win = await chrome.windows.getLastFocused({ populate: false });
    if (idle === "active" && win?.focused) {
      const [tab] = await chrome.tabs.query({ active: true, windowId: win.id });
      if (tab) focused = tab;
    }
  } catch {
    focused = null;
  }
  const previous = watching;
  const rule = focused && enforcementMode(enforcementState, now) === "budget"
    ? matchSiteRule(enforcementState, focused.url || "", now)
    : null;
  watching = rule ? { tabId: focused.id, rule, since: now } : null;
  if (previous) {
    const reason = await withBudget((budget) => {
      budget.spend(previous.rule, now - previous.since, now);
      return previous.tabId === watching?.tabId ? budget.exhausted(previous.rule, now) : null;
    });
    if (reason && focused) await closeForBudget(focused, focused.url, previous.rule, reason);
  }
}

async function closeForBudget(tab, url, rule, reason) {
  if (recentBlocks.seen(tab.id, url)) return;
  try {
    await removeReturningToPrevious(tab);
  } catch {
    // Already gone.
  }
  if (watching?.tabId === tab.id) watching = null;
  send(navigationBlockedMessage({ tab, url, rule, savedToReadAfter: false, trigger: "budget", detail: reason }));
}

/** Outside sessions: count the open, or close the tab if this site's budget is used up. */
async function checkBudget(tab, url) {
  const now = Date.now();
  if (enforcementMode(enforcementState, now) !== "budget") return;
  const rule = matchSiteRule(enforcementState, url, now);
  if (!rule) return;
  const reason = await withBudget((budget) => {
    const why = budget.exhausted(rule, now, true);
    if (!why) budget.arrive(rule, now);
    return why;
  });
  if (reason) {
    await closeForBudget(tab, url, rule, reason);
  } else {
    budgetTick();
  }
}

// ---- Blocked sites ----

async function enforce(tab, url, trigger) {
  await stateReady;
  if (!tab || tab.id === undefined || !url) return;
  const rule = matchFeedRule(enforcementState, url);
  if (!rule) {
    if (trigger === "navigation" && tab.active !== false) await checkBudget(tab, url);
    return;
  }
  if (recentBlocks.seen(tab.id, url)) return;

  const save = shouldSaveReadAfter(url, enforcementState);
  if (save) await saveReadAfter(url, tab);

  try {
    await removeReturningToPrevious(tab);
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

    await removeReturningToPrevious(tab);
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

chrome.tabs.onActivated.addListener(({ tabId, windowId }) => {
  chrome.tabs.get(tabId).then((tab) => {
    if (tab?.url && Date.now() >= selfActivatedUntil) stateReady.then(() => checkBudget(tab, tab.url));
  }).catch(() => {});
  historyReady.then(() => {
    tabHistory.activated(windowId, tabId);
    saveHistory();
  });
  publishActiveTab(tabId);
});

chrome.tabs.onRemoved.addListener((tabId) => {
  historyReady.then(() => {
    tabHistory.removed(tabId);
    saveHistory();
  });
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
  budgetTick();
});

// Minutes are counted on a 30-second alarm (the shortest MV3 allows) plus every tab change.
if (chrome.alarms) {
  chrome.alarms.create("budget-tick", { periodInMinutes: 0.5 });
  chrome.alarms.onAlarm.addListener((alarm) => {
    if (alarm.name === "budget-tick") budgetTick();
  });
}
if (chrome.idle) {
  chrome.idle.onStateChanged.addListener(() => budgetTick());
}

connect();
publishCurrentActiveTab();
stateReady.then(() => sweepOpenTabs());
