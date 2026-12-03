export const ranges = [
  ["cycle", "当前周期"],
  ["day", "今日"],
  ["week", "一周"],
  ["month", "一月"],
  ["all", "全部"],
];

export const keys = { prefs: "quota-preferences-v1", data: "quota-providers-v1" };

export const defaultPrefs = {
  slots: ["codex:primary", "claude:primary", "agy:primary", "codex:secondary"],
  pinned: true,
  used: false,
};

export const builtins = [
  { id: "codex", name: "Codex", shortName: "Codex", accentHex: "#557ee7" },
  { id: "claude", name: "Claude", shortName: "Claude", accentHex: "#c77453" },
  { id: "agy", name: "Antigravity", shortName: "AGY", accentHex: "#319478" },
];

const hour = 3_600_000;

export function timeStart(range, provider, window, now) {
  if (range === "cycle") {
    const reset = parseDate(provider?.[window + "ResetsAt"]);
    if (provider?.id !== "codex" || reset === null || reset <= now) return undefined;
    const start = reset - (window === "primary" ? 5 : 168) * hour;
    return start <= now ? start : undefined;
  }
  return { day: now - 24 * hour, week: now - 168 * hour, month: now - 720 * hour, all: null }[range];
}

export function parseDate(value) {
  if (!value) return null;
  const time = Date.parse(value);
  return Number.isFinite(time) ? time : null;
}

export function loadLocal(key, fallback) {
  try {
    return JSON.parse(localStorage.getItem(key)) ?? fallback;
  } catch {
    return fallback;
  }
}

export function saveLocal(key, value) {
  try {
    localStorage.setItem(key, JSON.stringify(value));
  } catch {
    // The active window can still use in-memory state when local storage is unavailable.
  }
}

export function preferences() {
  return { ...defaultPrefs, ...loadLocal(keys.prefs, {}) };
}

export function percentText(value) {
  return Number.isFinite(value) ? new Intl.NumberFormat("zh-CN", { maximumFractionDigits: 2 }).format(value) + "%" : "—";
}

export function quotaState(provider, period, now = Date.now()) {
  const observed = parseDate(provider.updatedAt);
  const reset = parseDate(provider[period + "ResetsAt"]);
  const percent = provider[period + "RemainingPercent"];
  return {
    percent: Number.isFinite(percent) ? percent : null,
    reset,
    stale: Number.isFinite(percent) && (
      provider.cached === true || (reset !== null && reset <= now) ||
      (provider.id === "codex" && provider.source === "Codex 本地会话" && observed !== null && now - observed > 15 * 60_000)
    ),
  };
}

export function resetText(reset, now = Date.now()) {
  if (reset === null) return "暂无重置时间";
  if (reset <= now) return "重置时间已过";
  const minutes = Math.ceil((reset - now) / 60_000);
  const days = Math.floor(minutes / 1440);
  const hours = Math.floor(minutes / 60) % 24;
  const rest = minutes % 60;
  if (days) return days + " 天 " + hours + " 小时后重置";
  if (hours) return hours + " 小时 " + rest + " 分后重置";
  return minutes + " 分钟后重置";
}

export function shortCount(number) {
  return new Intl.NumberFormat("zh-CN", { notation: "compact", maximumFractionDigits: 1 }).format(number);
}

export function estimatedMoney(value) {
  if (value > 0 && value < 0.01) return "< $0.01";
  return new Intl.NumberFormat("en-US", { style: "currency", currency: "USD" }).format(value);
}

export function sumBuckets(buckets) {
  const total = { ...buckets[0], tokens: 0, events: 0, estimatedUsd: 0, unpricedEvents: 0 };
  for (const bucket of buckets) {
    for (const field of ["tokens", "events", "estimatedUsd", "unpricedEvents"]) total[field] += bucket[field];
  }
  return total;
}
