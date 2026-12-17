// Pure feed-enforcement logic, shared by the service worker and node tests.
// Nothing here touches chrome.* so it can be tested deterministically.

import { domainFromUrl } from "./domain.js";

export const STATE_KEY = "enforcement_state";
export const READ_AFTER_KEY = "read_after";
export const READ_AFTER_LIMIT = 200;

export const DEFAULT_LISTING_PATTERNS = [
  "/", "/r/[^/]+/?", "/news", "/newest", "/front", "/home", "/explore", "/notifications"
];

/** Enforcement is on only while the app said so and its `enforcement_until` has not passed. */
export function isEnforcing(state, now = Date.now()) {
  if (!state || state.active !== true) return false;
  const until = Date.parse(state.enforcement_until || "");
  if (Number.isNaN(until)) return false;
  return now < until;
}

function matchValue(value, pattern, mode) {
  if (!value || !pattern) return false;
  const v = value.toLowerCase();
  const p = pattern.toLowerCase();
  switch (mode) {
    case "exact":
      return v === p;
    case "exact_or_subdomain":
      return v === p || v.endsWith(`.${p}`);
    case "substring":
      return v.includes(p);
    case "regex":
      try {
        return new RegExp(pattern, "i").test(value);
      } catch {
        return false;
      }
    default:
      return false;
  }
}

export function ruleMatches(rule, url) {
  if (!rule) return false;
  if (rule.target === "url") return matchValue(url, rule.pattern, rule.match_mode);
  return matchValue(domainFromUrl(url), rule.pattern, rule.match_mode);
}

function isHttpUrl(url) {
  return typeof url === "string" && /^https?:\/\//i.test(url);
}

function isAllowedDomain(state, url) {
  const domain = domainFromUrl(url);
  if (!domain) return false;
  return (state.allowed_domains || []).some((allowed) => matchValue(domain, allowed, "exact_or_subdomain"));
}

/** The blocked-site rule covering `url` (enforcement on, not an allowed domain), or null. */
export function matchSiteRule(state, url, now = Date.now()) {
  if (!isEnforcing(state, now) || !isHttpUrl(url)) return null;
  if (isAllowedDomain(state, url)) return null;
  return (state.feed_rules || []).find((rule) => ruleMatches(rule, url)) || null;
}

/** "block" during a session (until block_until), otherwise "budget". */
export function enforcementMode(state, now = Date.now()) {
  if (state?.mode !== "block") return "budget";
  const until = Date.parse(state.block_until || "");
  return Number.isNaN(until) || now >= until ? "budget" : "block";
}

/**
 * Returns the rule that closes `url` outright right now: any blocked site during a session.
 * Outside sessions sites are allowed within their budget (see SiteBudget), so this returns null.
 */
export function matchFeedRule(state, url, now = Date.now()) {
  if (enforcementMode(state, now) !== "block") return null;
  return matchSiteRule(state, url, now);
}

export const BUDGET_KEY = "site_budget";
/** Coming back to a site within this long continues the same visit rather than a new open. */
export const REVISIT_MS = 10 * 60 * 1000;
/** Gaps longer than this between ticks (sleep, browser in background) are not counted. */
export const MAX_TICK_MS = 90 * 1000;

/** Local wall-clock time as HH:MM. */
function clock(ms) {
  const d = new Date(ms);
  return `${String(d.getHours()).padStart(2, "0")}:${String(d.getMinutes()).padStart(2, "0")}`;
}

function localDay(now) {
  const d = new Date(now);
  return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, "0")}-${String(d.getDate()).padStart(2, "0")}`;
}

/**
 * Per-site use outside sessions: opens in the last hour and seconds today, keyed by rule pattern.
 * Plain data so it can live in chrome.storage.local.
 */
export class SiteBudget {
  constructor(data = {}, now = Date.now()) {
    const today = localDay(now);
    const sameDay = data.day === today;
    this.day = today;
    this.seconds = sameDay ? { ...(data.seconds || {}) } : {};
    this.opens = {};
    for (const [key, times] of Object.entries(data.opens || {})) {
      this.opens[key] = (times || []).filter((t) => now - t < 3600 * 1000);
    }
    this.lastSeen = { ...(data.lastSeen || {}) };
  }

  static from(data, now = Date.now()) {
    return new SiteBudget(data || {}, now);
  }

  toJSON() {
    return { day: this.day, seconds: this.seconds, opens: this.opens, lastSeen: this.lastSeen };
  }

  static key(rule) {
    return rule.pattern;
  }

  opensLastHour(rule, now = Date.now()) {
    return (this.opens[SiteBudget.key(rule)] || []).filter((t) => now - t < 3600 * 1000).length;
  }

  secondsToday(rule) {
    return this.seconds[SiteBudget.key(rule)] || 0;
  }

  /** True when arriving now would start a new open (not a continuation of the last visit). */
  isNewOpen(rule, now = Date.now()) {
    const last = this.lastSeen[SiteBudget.key(rule)];
    return last === undefined || now - last > REVISIT_MS;
  }

  /**
   * Why the site is closed now, or null if allowed. `arriving` counts the open about to happen.
   */
  exhausted(rule, now = Date.now(), arriving = false) {
    const minutes = rule.minutes_per_day ?? 20;
    const opens = rule.opens_per_hour ?? 3;
    if (this.secondsToday(rule) >= minutes * 60) return `${minutes} min used today, back tomorrow`;
    if (arriving && this.isNewOpen(rule, now) && this.opensLastHour(rule, now) >= opens) {
      return `${opens} open${opens === 1 ? "" : "s"} in the last hour, back at ${clock(this.reopensAt(rule, now))}`;
    }
    return null;
  }

  /** When the oldest open in the last hour ages out, freeing an open. */
  reopensAt(rule, now = Date.now()) {
    const recent = (this.opens[SiteBudget.key(rule)] || []).filter((t) => now - t < 3600 * 1000);
    return recent.length ? Math.min(...recent) + 3600 * 1000 : now;
  }

  /** Records arriving on the site; counts an open unless it continues the last visit. */
  arrive(rule, now = Date.now()) {
    const key = SiteBudget.key(rule);
    if (this.isNewOpen(rule, now)) {
      this.opens[key] = [...(this.opens[key] || []), now];
    }
    this.lastSeen[key] = now;
  }

  /** Adds time spent on the site since the previous tick. */
  spend(rule, ms, now = Date.now()) {
    const key = SiteBudget.key(rule);
    const counted = Math.max(0, Math.min(ms, MAX_TICK_MS));
    this.seconds[key] = (this.seconds[key] || 0) + counted / 1000;
    this.lastSeen[key] = now;
  }
}

/**
 * A listing is a feed page (site root, /r/<name>, /news, /home...). Anything else on a feed
 * site is a specific item worth saving for later.
 */
export function isListingUrl(url, patterns = DEFAULT_LISTING_PATTERNS) {
  let path;
  try {
    path = new URL(url).pathname || "/";
  } catch {
    return true;
  }
  if (path === "") path = "/";
  return patterns.some((pattern) => {
    try {
      return new RegExp(`^${pattern}$`, "i").test(path);
    } catch {
      return false;
    }
  });
}

export function shouldSaveReadAfter(url, state) {
  if (state?.save_read_after === false) return false;
  return !isListingUrl(url, state?.listing_patterns?.length ? state.listing_patterns : DEFAULT_LISTING_PATTERNS);
}

/** Adds an item to the bounded read-after list, newest first, one entry per URL. */
export function addReadAfter(list, item, limit = READ_AFTER_LIMIT) {
  const rest = (list || []).filter((existing) => existing.url !== item.url);
  return [item, ...rest].slice(0, limit);
}

/** Tabs that the sweep on enforcement start should close. */
export function tabsToSweep(state, tabs, now = Date.now()) {
  return (tabs || []).filter((tab) => tab.id !== undefined && matchFeedRule(state, tab.url || tab.pendingUrl || "", now));
}

/** True when enforcement just turned on, or its rules changed while on. */
export function needsSweep(previous, next, now = Date.now()) {
  if (enforcementMode(next, now) !== "block" || !isEnforcing(next, now)) return false;
  if (enforcementMode(previous, now) !== "block" || !isEnforcing(previous, now)) return true;
  return JSON.stringify(previous.feed_rules || []) !== JSON.stringify(next.feed_rules || []);
}

/**
 * Remembers recent blocks so the several events one navigation fires
 * (onBeforeNavigate, onUpdated, onHistoryStateUpdated) close and report only once.
 */
export class RecentBlocks {
  constructor(windowMs = 2000) {
    this.windowMs = windowMs;
    this.entries = new Map();
  }

  seen(tabId, url, now = Date.now()) {
    for (const [key, at] of this.entries) {
      if (now - at > this.windowMs) this.entries.delete(key);
    }
    const key = `${tabId}|${domainFromUrl(url)}`;
    if (this.entries.has(key)) return true;
    this.entries.set(key, now);
    return false;
  }
}

export function navigationBlockedMessage({ tab, url, rule, savedToReadAfter, trigger, detail = null, now = new Date() }) {
  return {
    type: "navigation_blocked",
    protocol_version: 1,
    timestamp: now.toISOString(),
    tab_id: tab.id,
    window_id: tab.windowId ?? null,
    url,
    domain: domainFromUrl(url) || "",
    title: tab.title || null,
    rule_id: rule?.id ?? null,
    saved_to_read_after: Boolean(savedToReadAfter),
    incognito: Boolean(tab.incognito),
    trigger,
    ...(detail ? { detail } : {})
  };
}

// Per-window tab activation history, so closing a blocked tab returns to the tab the user came
// from instead of the browser's default neighbour.
export class TabHistory {
  constructor(limit = 30) {
    this.limit = limit;
    this.byWindow = {};
  }

  static from(object, limit = 30) {
    const history = new TabHistory(limit);
    if (object && typeof object === "object") {
      for (const [windowId, ids] of Object.entries(object)) {
        if (Array.isArray(ids)) history.byWindow[windowId] = ids.filter(Number.isInteger).slice(-limit);
      }
    }
    return history;
  }

  activated(windowId, tabId) {
    const key = String(windowId);
    const ids = (this.byWindow[key] || []).filter((id) => id !== tabId);
    ids.push(tabId);
    this.byWindow[key] = ids.slice(-this.limit);
  }

  removed(tabId) {
    for (const key of Object.keys(this.byWindow)) {
      this.byWindow[key] = this.byWindow[key].filter((id) => id !== tabId);
      if (this.byWindow[key].length === 0) delete this.byWindow[key];
    }
  }

  /** Most recently active tabs in the window other than `tabId`, newest first. */
  candidates(windowId, tabId) {
    return (this.byWindow[String(windowId)] || []).filter((id) => id !== tabId).reverse();
  }

  toJSON() {
    return this.byWindow;
  }
}

/**
 * Which tab to show after closing `current`: the most recent tab in our activation history,
 * else the window's most recently accessed tab (`lastAccessed`), else the tab that opened it.
 */
export function pickPreviousTab(historyCandidates, windowTabs, current) {
  const others = windowTabs.filter((tab) => tab.id !== current.id && tab.windowId === current.windowId);
  const ids = new Set(others.map((tab) => tab.id));
  const fromHistory = historyCandidates.find((id) => ids.has(id));
  if (fromHistory !== undefined) return fromHistory;
  const byAccess = others
    .filter((tab) => typeof tab.lastAccessed === "number")
    .sort((a, b) => b.lastAccessed - a.lastAccessed)[0];
  if (byAccess) return byAccess.id;
  if (current.openerTabId !== undefined && ids.has(current.openerTabId)) return current.openerTabId;
  return null;
}
