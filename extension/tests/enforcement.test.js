import assert from "node:assert/strict";
import test from "node:test";
import {
  RecentBlocks,
  addReadAfter,
  isEnforcing,
  isListingUrl,
  matchFeedRule,
  navigationBlockedMessage,
  needsSweep,
  ruleMatches,
  shouldSaveReadAfter,
  tabsToSweep
} from "../src/enforcement.js";

const NOW = Date.parse("2026-12-16T10:00:00-08:00");
const LATER = "2026-12-16T18:30:00-08:00";

function state(overrides = {}) {
  return {
    type: "enforcement_state",
    protocol_version: 1,
    active: true,
    day_state: "unit",
    enforcement_until: LATER,
    feed_rules: [
      { id: "r1", pattern: "reddit.com", match_mode: "exact_or_subdomain", target: "domain" },
      { id: "r2", pattern: "news.ycombinator.com", match_mode: "exact_or_subdomain", target: "domain" },
      { id: "r3", pattern: "x.com", match_mode: "exact_or_subdomain", target: "domain" }
    ],
    listing_patterns: ["/", "/r/[^/]+/?", "/news", "/newest", "/front", "/home", "/explore", "/notifications"],
    allowed_domains: [],
    ...overrides
  };
}

test("rule matching respects match mode and target", () => {
  const rule = { pattern: "reddit.com", match_mode: "exact_or_subdomain", target: "domain" };
  assert.equal(ruleMatches(rule, "https://reddit.com/"), true);
  assert.equal(ruleMatches(rule, "https://old.reddit.com/r/x"), true);
  assert.equal(ruleMatches(rule, "https://notreddit.com/"), false);
  assert.equal(ruleMatches({ pattern: "x.com", match_mode: "exact", target: "domain" }, "https://www.x.com/"), false);
  assert.equal(ruleMatches({ pattern: "/shorts/", match_mode: "substring", target: "url" }, "https://youtube.com/shorts/abc"), true);
  assert.equal(ruleMatches({ pattern: "^https://(www\\.)?x\\.com", match_mode: "regex", target: "url" }, "https://www.x.com/home"), true);
  assert.equal(ruleMatches({ pattern: "([", match_mode: "regex", target: "url" }, "https://x.com"), false);
});

test("feed rules only block while enforcing, and not allowed domains or non-http URLs", () => {
  assert.equal(matchFeedRule(state(), "https://news.ycombinator.com/", NOW).id, "r2");
  assert.equal(matchFeedRule(state(), "https://github.com/", NOW), null);
  assert.equal(matchFeedRule(state({ active: false }), "https://reddit.com/", NOW), null);
  assert.equal(matchFeedRule(state(), "chrome://extensions", NOW), null);
  assert.equal(matchFeedRule(state({ allowed_domains: ["reddit.com"] }), "https://www.reddit.com/", NOW), null);
  assert.equal(matchFeedRule(null, "https://reddit.com/", NOW), null);
});

test("cached state expires at enforcement_until (fail-open after the working day)", () => {
  assert.equal(isEnforcing(state(), NOW), true);
  assert.equal(isEnforcing(state(), Date.parse(LATER) + 1), false);
  assert.equal(isEnforcing(state({ enforcement_until: "garbage" }), NOW), false);
  assert.equal(matchFeedRule(state(), "https://reddit.com/", Date.parse(LATER) + 1), null);
});

test("listing pages are not saved; specific items are", () => {
  const listings = [
    "https://reddit.com/",
    "https://www.reddit.com",
    "https://www.reddit.com/r/programming/",
    "https://www.reddit.com/r/programming",
    "https://news.ycombinator.com/news?p=2",
    "https://news.ycombinator.com/newest",
    "https://x.com/home",
    "https://x.com/explore",
    "https://x.com/notifications"
  ];
  for (const url of listings) assert.equal(isListingUrl(url), true, url);

  const items = [
    "https://www.reddit.com/r/programming/comments/abc/title/",
    "https://news.ycombinator.com/item?id=1",
    "https://x.com/someone/status/123"
  ];
  for (const url of items) {
    assert.equal(isListingUrl(url), false, url);
    assert.equal(shouldSaveReadAfter(url, state()), true, url);
  }
});

test("read-after list dedupes by URL, keeps newest first, and is bounded", () => {
  let list = [];
  list = addReadAfter(list, { url: "a", saved_at: "1" });
  list = addReadAfter(list, { url: "b", saved_at: "2" });
  list = addReadAfter(list, { url: "a", saved_at: "3" });
  assert.deepEqual(list.map((item) => item.url), ["a", "b"]);
  assert.equal(list[0].saved_at, "3");
  for (let i = 0; i < 10; i += 1) list = addReadAfter(list, { url: `u${i}` }, 5);
  assert.equal(list.length, 5);
});

test("sweep closes matching open tabs when enforcement starts or rules change", () => {
  const tabs = [
    { id: 1, url: "https://reddit.com/r/x" },
    { id: 2, url: "https://overleaf.com/project/1" },
    { id: 3, pendingUrl: "https://x.com/home" },
    { url: "https://reddit.com" }
  ];
  assert.deepEqual(tabsToSweep(state(), tabs, NOW).map((tab) => tab.id), [1, 3]);
  assert.deepEqual(tabsToSweep(state({ active: false }), tabs, NOW), []);

  assert.equal(needsSweep(null, state(), NOW), true);
  assert.equal(needsSweep(state({ active: false }), state(), NOW), true);
  assert.equal(needsSweep(state(), state(), NOW), false);
  assert.equal(needsSweep(state(), state({ feed_rules: [] }), NOW), true);
  assert.equal(needsSweep(state(), state({ active: false }), NOW), false);
});

test("one navigation reported once across duplicate browser events", () => {
  const recent = new RecentBlocks(2000);
  assert.equal(recent.seen(7, "https://reddit.com/", 0), false);
  assert.equal(recent.seen(7, "https://reddit.com/r/x", 500), true);
  assert.equal(recent.seen(8, "https://reddit.com/", 500), false);
  assert.equal(recent.seen(7, "https://reddit.com/", 3000), false);
});

test("navigation_blocked message has the protocol shape", () => {
  const message = navigationBlockedMessage({
    tab: { id: 123, windowId: 42, title: "HN", incognito: false },
    url: "https://news.ycombinator.com/item?id=1",
    rule: { id: "r2" },
    savedToReadAfter: true,
    trigger: "navigation",
    now: new Date("2026-12-16T18:00:00Z")
  });
  assert.deepEqual(message, {
    type: "navigation_blocked",
    protocol_version: 1,
    timestamp: "2026-12-16T18:00:00.000Z",
    tab_id: 123,
    window_id: 42,
    url: "https://news.ycombinator.com/item?id=1",
    domain: "news.ycombinator.com",
    title: "HN",
    rule_id: "r2",
    saved_to_read_after: true,
    incognito: false,
    trigger: "navigation"
  });
});
