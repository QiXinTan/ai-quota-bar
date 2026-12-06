import { builtins } from "./model.mjs";

const numbers = [[72, 46], [83, 64], [61, 79]];
export const demo = builtins.map((provider, index) => ({
  ...provider,
  source: "示例数据",
  primaryLabel: "5 小时",
  secondaryLabel: "每周",
  primaryRemainingPercent: numbers[index][0],
  secondaryRemainingPercent: numbers[index][1],
  primaryResetsAt: new Date(Date.now() + (136 + index * 18) * 60_000).toISOString(),
  secondaryResetsAt: new Date(Date.now() + (89 + index * 12) * 3_600_000).toISOString(),
  updatedAt: new Date().toISOString(),
}));

export function demoUsage(start, end) {
  const counts = [15, 33, 21, 48, 65, 39, 76, 53, 69, 44, 86, 60];
  const first = start ?? end - 90 * 86_400_000;
  return counts.map((count, index) => ({
    startMs: Math.round(first + (end - first) * index / counts.length),
    tokens: count * 2900,
    events: Math.round(count / 4),
    estimatedUsd: count * 0.023,
    unpricedEvents: 0,
  }));
}
