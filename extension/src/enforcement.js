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

/** Returns the feed rule that blocks `url` right now, or null. */
export function matchFeedRule(state, url, now = Date.now()) {
  if (!isEnforcing(state, now) || !isHttpUrl(url)) return null;
  if (isAllowedDomain(state, url)) return null;
  return (state.feed_rules || []).find((rule) => ruleMatches(rule, url)) || null;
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
  if (!isEnforcing(next, now)) return false;
  if (!isEnforcing(previous, now)) return true;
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

export function navigationBlockedMessage({ tab, url, rule, savedToReadAfter, trigger, now = new Date() }) {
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
    trigger
  };
}
