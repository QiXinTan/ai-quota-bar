import { builtins, keys, preferences, loadLocal, quotaState, percentText } from "./model.mjs";
import { demo } from "./demo.mjs";

const native = window.__TAURI__;
const container = document.getElementById("widget");

container.innerHTML = [
  '<header class="widget-header" data-tauri-drag-region><h1 data-tauri-drag-region>额度速览</h1><button type="button" class="icon-button" aria-label="关闭小窗">×</button></header>',
  '<div id="slots" class="slots"></div>',
  '<p class="widget-foot">点击圆环查看详情</p>',
].join("");

container.querySelector("button").onclick = () => native ? native.core.invoke("conceal") : window.close();

function draw() {
  const prefs = preferences();
  if (native) native.core.invoke("configure_widget", { pinned: prefs.pinned }).catch(() => {});
  const data = native ? loadLocal(keys.data, builtins) : demo;
  const slots = prefs.slots.map((slot) => {
    const [id, period] = slot.split(":");
    const provider = data.find((item) => item.id === id);
    const cell = document.createElement(provider ? "button" : "span");
    cell.className = "slot";
    const circle = document.createElement("span");
    circle.className = "ring";
    let percent = null;
    if (provider && period === "budget" && provider.budgetUsd > 0 && provider.spendUsd != null) {
      percent = Math.max(0, Math.min(100, 100 - 100 * provider.spendUsd / provider.budgetUsd));
    } else if (provider) {
      const state = quotaState(provider, period);
      percent = state.percent;
      cell.classList.toggle("stale", state.stale);
    }
    if (percent === null) circle.classList.add("missing");
    const color = /^#[0-9a-f]{6}$/i.test(provider?.accentHex ?? "") ? provider.accentHex : "#557ee7";
    cell.style.setProperty("--provider", color);
    circle.style.setProperty("--progress", (percent ?? 0) + "%");
    const value = document.createElement("strong");
    value.textContent = percentText(percent === null || !prefs.used ? percent : 100 - percent);
    if (percent !== null && prefs.used) circle.style.setProperty("--progress", 100 - percent + "%");
    circle.append(value);
    const label = document.createElement("span");
    label.className = "slot-label-text";
    label.textContent = provider ? provider.shortName || provider.name : "—";
    if (provider) {
      cell.type = "button";
      cell.title = provider.name + " · " + (provider[period + "Label"] || "预算余量") + (cell.classList.contains("stale") ? " · 旧读数" : "");
      cell.onclick = () => native ? native.core.invoke("open_details", { provider: provider.id }) : window.open("./index.html");
    }
    cell.append(circle, label);
    return cell;
  });
  document.getElementById("slots").replaceChildren(...slots);
}

window.addEventListener("storage", (event) => {
  if ([keys.prefs, keys.data].includes(event.key)) draw();
});
draw();
