import assert from "node:assert/strict";
import test from "node:test";
import { domainFromUrl, domainsMatch } from "../src/domain.js";

test("domain match allows exact and subdomain only", () => {
  assert.equal(domainsMatch("example.com", "example.com"), true);
  assert.equal(domainsMatch("media.example.com", "example.com"), true);
  assert.equal(domainsMatch("badexample.com", "example.com"), false);
  assert.equal(domainsMatch("MEDIA.EXAMPLE.COM", "example.com"), true);
});

test("domain extraction normalizes valid URLs and rejects invalid URLs", () => {
  assert.equal(domainFromUrl("https://Media.Example.com/watch"), "media.example.com");
  assert.equal(domainFromUrl("not a URL"), null);
});
