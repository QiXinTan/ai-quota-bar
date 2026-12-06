import test from "node:test";
import assert from "node:assert/strict";
import { quotaState, percentText, timeStart, sumBuckets } from "../ui/model.mjs";

test("expired quota remains visible and is marked stale", () => {
  const provider = { id: "codex", primaryRemainingPercent: 0.4, primaryResetsAt: "2026-11-30T01:00:00Z" };
  const state = quotaState(provider, "primary", Date.parse("2026-11-30T02:00:00Z"));
  assert.equal(percentText(state.percent), "0.4%");
  assert.ok(state.stale);
});

test("cycle uses the selected window and rejects expired or missing reset", () => {
  const provider = { id: "codex", secondaryResetsAt: "2026-12-07T00:00:00Z" };
  const now = Date.parse("2026-12-03T00:00:00Z");
  assert.equal(timeStart("cycle", provider, "secondary", now), Date.parse("2026-11-30T00:00:00Z"));
  assert.equal(timeStart("cycle", provider, "primary", now), undefined);
  assert.equal(timeStart("cycle", provider, "secondary", now + 10 * 86_400_000), undefined);
});

test("summary keeps unknown costs separate from known estimates", () => {
  const buckets = [
    { tokens: 10, events: 1, estimatedUsd: 0, unpricedEvents: 1 },
    { tokens: 12, events: 1, estimatedUsd: 0.2, unpricedEvents: 0 },
  ];
  assert.deepEqual(sumBuckets(buckets), { tokens: 22, events: 2, estimatedUsd: 0.2, unpricedEvents: 1 });
});
