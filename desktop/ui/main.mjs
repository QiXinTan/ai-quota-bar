import {
  builtins, ranges, keys, preferences, loadLocal, saveLocal, quotaState, resetText,
  percentText, shortCount, estimatedMoney, sumBuckets, timeStart,
} from "./model.mjs";
import { demo, demoUsage } from "./demo.mjs";

const native = window.__TAURI__;
const invoke = (name, args) => native.core.invoke(name, args);
const $ = (id) => document.getElementById(id);
const providerGlyph = { codex: "›_", claude: "✳", agy: "✧" };

let providers = native ? loadLocal(keys.data, builtins).map((item) => ({ ...item, cached: true })) : demo;
let prefs = preferences();
let selected = prefs.selected ?? "codex";
let range = "cycle";
let period = "primary";
let usageTicket = 0;
let refreshTicket = 0;
let visible = true;
let quotaTimer;

$("app").innerHTML = [
  '<header class="header"><div class="brand"><span class="brand-icon" aria-hidden="true"><i></i><i></i></span><div><h1>ai额度计</h1><p>AI Quota Bar</p></div></div><button id="refresh" class="icon-button" type="button" aria-label="刷新数据" title="刷新数据">↻</button></header>',
  '<p id="demo-label" class="preview-label" hidden>界面预览 · 示例数据</p>',
  '<nav id="providers" class="provider-tabs" aria-label="服务"></nav>',
  '<section class="quota-section" aria-labelledby="provider-title"><div class="section-heading"><h2 id="provider-title"></h2><span id="quota-source"></span></div><div class="quota-grid"><div id="primary"></div><div id="secondary"></div></div><p id="quota-message" class="quota-message" hidden></p></section>',
  '<section class="usage-section" aria-labelledby="usage-title"><div class="section-heading"><h2 id="usage-title">本地用量</h2><span>API 等效估算</span></div><div id="ranges" class="range-tabs" aria-label="统计范围"></div><div id="usage" class="usage-body" aria-live="polite"></div></section>',
  '<footer><button id="widget-link" class="footer-button" type="button"><span aria-hidden="true">▦</span> 小窗</button><button id="settings-link" class="footer-button" type="button"><span aria-hidden="true">⚙</span> 设置</button><span id="refreshed" role="status"></span></footer>',
  '<dialog id="settings"><form method="dialog"><div class="section-heading"><h2>设置</h2><button value="close" aria-label="关闭设置" class="icon-button">×</button></div><fieldset><legend>2×2 小窗</legend><label class="checkbox"><input id="pinned" type="checkbox"> 请求窗口置顶</label><label class="checkbox"><input id="used" type="checkbox"> 显示已用百分比</label><div id="slot-settings"></div></fieldset><fieldset><legend>外部 JSON Harness</legend><p id="harness-path" class="path"></p></fieldset><button type="button" id="quit" class="footer-button">退出应用</button></form></dialog>',
].join("");

function current() {
  return providers.find((provider) => provider.id === selected) ?? providers[0];
}

function make(tag, className, text) {
  const element = document.createElement(tag);
  if (className) element.className = className;
  if (text !== undefined) element.textContent = text;
  return element;
}

function accent(value) {
  return /^#[0-9a-f]{6}$/i.test(value ?? "") ? value : "#557ee7";
}

function renderProviders() {
  const buttons = providers.map((provider) => {
    const button = make("button", "provider");
    button.type = "button";
    button.dataset.provider = provider.id;
    button.setAttribute("aria-pressed", String(provider.id === selected));
    button.style.setProperty("--provider", accent(provider.accentHex));
    const glyph = make("span", "provider-icon", providerGlyph[provider.id] ?? "·");
    glyph.setAttribute("aria-hidden", "true");
    button.append(glyph, make("span", "", provider.shortName || provider.name));
    button.addEventListener("click", () => selectProvider(provider.id, true));
    return button;
  });
  $("providers").replaceChildren(...buttons);
}

function selectProvider(id, retainFocus = false) {
  if (!providers.some((provider) => provider.id === id)) return;
  selected = id;
  period = "primary";
  if (timeStart("cycle", current(), period, Date.now()) === undefined && range === "cycle") range = "day";
  prefs = { ...prefs, selected };
  saveLocal(keys.prefs, prefs);
  renderProviders();
  if (retainFocus) Array.from($("providers").children).find((button) => button.dataset.provider === id)?.focus();
  renderQuota();
  updateUsage();
}

function ringCard(provider, key, label) {
  const state = quotaState(provider, key);
  const clickable = timeStart("cycle", provider, key, Date.now()) !== undefined;
  const card = make(clickable ? "button" : "div", "quota-card");
  if (clickable) {
    card.type = "button";
    card.setAttribute("aria-pressed", String(period === key && range === "cycle"));
    card.addEventListener("click", () => {
      period = key;
      range = "cycle";
      renderQuota();
      $(key).querySelector("button")?.focus();
      updateUsage();
    });
  }
  card.style.setProperty("--provider", accent(provider.accentHex));
  if (state.percent !== null && state.percent < 20) card.classList.add("low");
  if (state.stale) card.classList.add("stale");
  const ring = make("span", "ring");
  ring.style.setProperty("--progress", (state.percent ?? 0) + "%");
  if (state.percent === null) ring.classList.add("missing");
  ring.append(make("strong", "", percentText(state.percent)), make("small", "", state.stale ? "旧读数" : "剩余"));
  card.append(make("span", "ring-label", label), ring, make("span", "ring-reset", resetText(state.reset)));
  return card;
}

function renderQuota() {
  const provider = current();
  $("provider-title").textContent = provider.name;
  $("quota-source").textContent = provider.source || "暂无来源";
  $("primary").replaceChildren(ringCard(provider, "primary", provider.primaryLabel || "主额度"));
  $("secondary").replaceChildren(ringCard(provider, "secondary", provider.secondaryLabel || "副额度"));
  const message = $("quota-message");
  const detail = provider.note || (provider.spendUsd != null
    ? "已用 " + estimatedMoney(provider.spendUsd) + (provider.budgetUsd != null ? " / 预算 " + estimatedMoney(provider.budgetUsd) : "")
    : "");
  const missing = provider.id === "codex" ? "尚未读到 Codex 会话额度。完成一次 Codex 请求后刷新。" : "可通过设置中的 JSON Harness 目录接入额度。";
  message.textContent = detail || (provider.source ? "" : missing);
  message.hidden = !message.textContent;
}

function renderRanges() {
  const hasCycle = timeStart("cycle", current(), period, Date.now()) !== undefined;
  if (range === "cycle" && !hasCycle) range = "day";
  $("ranges").replaceChildren(...ranges.map(([id, label]) => {
    const button = make("button", "", label);
    button.type = "button";
    button.disabled = id === "cycle" && !hasCycle;
    button.setAttribute("aria-pressed", String(range === id));
    button.addEventListener("click", () => {
      range = id;
      updateUsage();
      $("ranges").querySelector('[aria-pressed="true"]')?.focus();
    });
    return button;
  }));
}

function chartSummary(value, heading) {
  const text = make("div", "summary");
  const priced = value.events > value.unpricedEvents;
  text.append(make("strong", "", priced ? estimatedMoney(value.estimatedUsd) : "—"),
    make("span", "", shortCount(value.tokens) + " Token · " + value.events + " 条记录"),
    make("small", "summary-label", value.unpricedEvents ? heading + " · " + value.unpricedEvents + " 条无参考价" : heading));
  return text;
}

function renderChart(buckets) {
  const total = sumBuckets(buckets);
  if (!total.events) {
    $("usage").replaceChildren(make("p", "empty", "这个时间范围内暂无本地用量记录。"));
    return;
  }
  const date = new Intl.DateTimeFormat("zh-CN", { month: "numeric", day: "numeric", hour: "2-digit", minute: "2-digit" });
  const summary = make("div", "chart-metrics");
  const totalLabel = "区间总计";
  const select = (bucket) => summary.replaceChildren(bucket ? chartSummary(bucket, date.format(bucket.startMs)) : chartSummary(total, totalLabel));
  select();
  const chart = make("div", "chart");
  chart.setAttribute("aria-label", "本地 Token 用量分布");
  chart.setAttribute("role", "group");
  const max = Math.max(1, ...buckets.map((bucket) => bucket.tokens));
  chart.style.setProperty("--provider", accent(current().accentHex));
  for (const [index, bucket] of buckets.entries()) {
    const bar = make("button", "bar");
    bar.type = "button";
    bar.tabIndex = index === 0 ? 0 : -1;
    bar.style.setProperty("--height", (bucket.tokens / max * 100) + "%");
    bar.setAttribute("aria-label", date.format(bucket.startMs) + "，" + bucket.tokens + " Token，" + bucket.events + " 条记录");
    bar.addEventListener("pointerenter", () => select(bucket));
    bar.addEventListener("focus", () => {
      for (const sibling of chart.children) sibling.tabIndex = sibling === bar ? 0 : -1;
      select(bucket);
    });
    bar.addEventListener("keydown", (event) => {
      const next = { ArrowLeft: index - 1, ArrowRight: index + 1, Home: 0, End: buckets.length - 1 }[event.key];
      if (next === undefined) return;
      event.preventDefault();
      chart.children[Math.min(buckets.length - 1, Math.max(0, next))].focus();
    });
    chart.append(bar);
  }
  chart.addEventListener("pointerleave", () => {
    const focused = Array.from(chart.children).indexOf(document.activeElement);
    select(buckets[focused]);
  });
  chart.addEventListener("focusout", (event) => {
    if (!chart.contains(event.relatedTarget)) select();
  });
  const axis = make("div", "axis");
  const day = new Intl.DateTimeFormat("zh-CN", { month: "numeric", day: "numeric", hour: "2-digit" });
  axis.append(make("span", "", day.format(buckets[0].startMs)), make("span", "", day.format(buckets.at(-1).startMs)));
  $("usage").replaceChildren(summary, chart, axis);
}

async function updateUsage() {
  renderRanges();
  const request = ++usageTicket;
  const id = selected;
  if (native && !["codex", "claude"].includes(id)) {
    $("usage").replaceChildren(make("p", "empty", "此来源提供额度快照。"));
    return;
  }
  const end = Date.now();
  const start = timeStart(range, current(), period, end);
  $("usage").replaceChildren(make("p", "empty", "正在本地读取用量…"));
  try {
    const buckets = native ? await invoke("read_usage", { provider: id, start: start ?? null, end }) : demoUsage(start, end);
    if (!visible || request !== usageTicket) return;
    if (buckets) renderChart(buckets);
    else $("usage").replaceChildren(make("p", "empty", "尚未找到可读取的本地用量目录。"));
  } catch {
    if (visible && request === usageTicket) $("usage").replaceChildren(make("p", "empty", "读取本地用量失败，请刷新重试。"));
  }
}

function refreshQuotaTimers() {
  for (const key of ["primary", "secondary"]) {
    const state = quotaState(current(), key);
    $(key).querySelector(".ring-reset").textContent = resetText(state.reset);
    $(key).querySelector(".quota-card").classList.toggle("stale", state.stale);
    $(key).querySelector(".ring small").textContent = state.stale ? "旧读数" : "剩余";
  }
  if (range === "cycle" && timeStart("cycle", current(), period, Date.now()) === undefined) updateUsage();
}

async function refresh() {
  if (!visible) return;
  const request = ++refreshTicket;
  $("refresh").disabled = true;
  $("refreshed").textContent = "正在刷新";
  try {
    if (native) {
      const observed = await invoke("read_providers");
      if (!visible || request !== refreshTicket) return;
      providers = observed.map((item) => {
        if (item.source || item.id !== "codex") return item;
        const previous = providers.find((provider) => provider.id === item.id && provider.source === "Codex 本地会话");
        return previous ? { ...previous, cached: true } : item;
      });
      saveLocal(keys.data, providers);
    }
    if (!providers.some((item) => item.id === selected)) selected = providers[0].id;
    renderProviders();
    renderQuota();
    $("refreshed").textContent = "检查于 " + new Intl.DateTimeFormat("zh-CN", { timeStyle: "short" }).format(Date.now());
    await updateUsage();
  } catch {
    if (visible && request === refreshTicket) $("refreshed").textContent = "刷新失败";
  } finally {
    if (request === refreshTicket) $("refresh").disabled = false;
  }
}

function updatePrefs(settings) {
  prefs = { ...prefs, ...settings };
  saveLocal(keys.prefs, prefs);
}

$("refresh").onclick = refresh;
$("widget-link").onclick = () => {
  if (native) invoke("widget").catch(() => { $("refreshed").textContent = "无法打开小窗"; });
  else window.open("./widget.html", "quota-widget", "popup,width=256,height=282");
};
$("settings-link").onclick = async () => {
  $("pinned").checked = prefs.pinned;
  $("used").checked = prefs.used;
  $("slot-settings").replaceChildren(...prefs.slots.map((slot, index) => {
    const label = make("label", "slot-label", ["左上", "右上", "左下", "右下"][index]);
    const list = make("select");
    list.add(new Option("留空", ""));
    for (const provider of providers) {
      for (const key of ["primary", "secondary", "budget"]) {
        if (key === "budget" && provider.budgetUsd == null) continue;
        const text = key === "budget" ? "预算余量" : provider[key + "Label"] || (key === "primary" ? "主额度" : "副额度");
        list.add(new Option(provider.name + " · " + text, provider.id + ":" + key));
      }
    }
    if (slot && !Array.from(list.options).some((option) => option.value === slot)) list.add(new Option("暂缺 · " + slot, slot));
    list.value = slot;
    list.onchange = () => updatePrefs({ slots: prefs.slots.map((old, at) => at === index ? list.value : old) });
    label.append(list);
    return label;
  }));
  $("settings").showModal();
  $("harness-path").textContent = native ? await invoke("harness_location").catch(() => "路径读取失败") : "~/.config/ai-quota-bar/harnesses";
};
$("pinned").onchange = () => {
  updatePrefs({ pinned: $("pinned").checked });
  if (native) invoke("configure_widget", { pinned: prefs.pinned }).catch(() => {});
};
$("used").onchange = () => updatePrefs({ used: $("used").checked });
$("quit").hidden = !native;
$("quit").onclick = () => invoke("quit_app");
$("demo-label").hidden = Boolean(native);

if (native) {
  const listen = native.event.listen;
  await Promise.all([
    listen("app-opened", () => {
      visible = true;
      if (!quotaTimer) quotaTimer = setInterval(refreshQuotaTimers, 30_000);
      refresh();
    }),
    listen("app-hidden", () => {
      visible = false;
      refreshTicket++;
      usageTicket++;
      clearInterval(quotaTimer);
      quotaTimer = undefined;
    }),
    listen("select-provider", ({ payload }) => selectProvider(payload)),
  ]);
  document.addEventListener("keydown", (event) => {
    if (event.key === "Escape" && !$("settings").open) invoke("conceal");
  });
  quotaTimer = setInterval(refreshQuotaTimers, 30_000);
}

renderProviders();
renderQuota();
refresh();
