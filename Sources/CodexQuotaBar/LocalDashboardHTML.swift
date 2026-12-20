import Foundation

/// Single-file, zero-CDN, frosted-glass macOS-style web dashboard served locally on 127.0.0.1.
/// Matches the native SwiftUI visual language of ai额度计 across Codex, Claude, AGY, and External AI Harnesses.
enum LocalDashboardHTML {
    static let page: String = ###"""
<!DOCTYPE html>
<html lang="zh-CN" data-theme="dark">
<head>
<meta charset="utf-8" />
<meta name="viewport" content="width=device-width, initial-scale=1" />
<title>ai额度计 · 多平台 AI 额度与消费看板</title>
<style>
  :root {
    --bg-base: #0b0d14;
    --bg-elevated: rgba(23, 27, 39, 0.72);
    --bg-card: rgba(28, 32, 46, 0.68);
    --bg-card-hover: rgba(36, 42, 60, 0.78);
    --bg-input: rgba(15, 18, 28, 0.72);
    --bg-pill: rgba(255, 255, 255, 0.06);
    --bg-pill-active: rgba(255, 255, 255, 0.14);
    --border: rgba(255, 255, 255, 0.085);
    --border-strong: rgba(255, 255, 255, 0.15);
    --text-primary: rgba(245, 247, 252, 0.96);
    --text-secondary: rgba(186, 196, 218, 0.76);
    --text-tertiary: rgba(140, 152, 178, 0.58);
    --ring-track: rgba(255, 255, 255, 0.09);
    --bar-empty: rgba(255, 255, 255, 0.06);
    --shadow-card: 0 12px 34px rgba(0, 0, 0, 0.32), inset 0 1px 0 rgba(255, 255, 255, 0.07);
    --accent: #38bdf8;
    --accent-2: #818cf8;
    --glow: rgba(56, 189, 248, 0.15);
    --codex: #10b981;
    --codex-2: #14b8a6;
    --claude: #e6804d;
    --claude-2: #f59e0b;
    --agy: #8b5cf6;
    --agy-2: #3b82f6;
    --danger: #ef4444;
    --warn: #f59e0b;
    --radius-xl: 20px;
    --radius-lg: 16px;
    --radius-md: 12px;
    --radius-sm: 8px;
  }

  html[data-theme="light"] {
    --bg-base: #f2f4f8;
    --bg-elevated: rgba(255, 255, 255, 0.78);
    --bg-card: rgba(255, 255, 255, 0.82);
    --bg-card-hover: rgba(255, 255, 255, 0.96);
    --bg-input: rgba(243, 245, 250, 0.92);
    --bg-pill: rgba(15, 23, 42, 0.055);
    --bg-pill-active: rgba(15, 23, 42, 0.11);
    --border: rgba(15, 23, 42, 0.08);
    --border-strong: rgba(15, 23, 42, 0.15);
    --text-primary: rgba(15, 23, 42, 0.94);
    --text-secondary: rgba(51, 65, 85, 0.78);
    --text-tertiary: rgba(100, 116, 139, 0.72);
    --ring-track: rgba(15, 23, 42, 0.085);
    --bar-empty: rgba(15, 23, 42, 0.06);
    --shadow-card: 0 8px 26px rgba(15, 23, 42, 0.06), inset 0 1px 0 rgba(255, 255, 255, 0.9);
  }

  * { box-sizing: border-box; margin: 0; padding: 0; }
  body {
    font-family: -apple-system, BlinkMacSystemFont, "SF Pro Display", "SF Pro Text", "PingFang SC", "Helvetica Neue", sans-serif;
    background: var(--bg-base);
    color: var(--text-primary);
    min-height: 100vh;
    -webkit-font-smoothing: antialiased;
    overflow-x: hidden;
    transition: background 0.25s ease, color 0.25s ease;
  }

  .ambient {
    position: fixed;
    inset: 0;
    pointer-events: none;
    z-index: 0;
    background:
      radial-gradient(900px 420px at 18% -8%, var(--glow), transparent 65%),
      radial-gradient(700px 380px at 85% 4%, rgba(139, 92, 246, 0.09), transparent 65%);
    transition: background 0.4s ease;
  }

  .mono { font-variant-numeric: tabular-nums; }

  /* Sticky Frosted Glass Header */
  .topbar {
    position: sticky;
    top: 0;
    z-index: 40;
    backdrop-filter: blur(28px) saturate(170%);
    -webkit-backdrop-filter: blur(28px) saturate(170%);
    background: var(--bg-elevated);
    border-bottom: 1px solid var(--border);
  }
  .topbar-inner {
    max-width: 1220px;
    margin: 0 auto;
    padding: 12px 24px;
    display: flex;
    align-items: center;
    justify-content: space-between;
    gap: 14px;
    flex-wrap: wrap;
  }

  .brand {
    display: flex;
    align-items: center;
    gap: 10px;
    min-width: 170px;
  }
  .brand-mark {
    width: 30px;
    height: 30px;
    border-radius: 9px;
    background: linear-gradient(135deg, var(--accent), var(--accent-2));
    display: grid;
    place-items: center;
    box-shadow: 0 4px 14px var(--glow);
    flex-shrink: 0;
  }
  .brand-title {
    font-size: 15px;
    font-weight: 700;
    letter-spacing: -0.02em;
    line-height: 1.15;
  }
  .brand-sub {
    font-size: 11px;
    color: var(--text-tertiary);
    display: flex;
    align-items: center;
    gap: 5px;
    margin-top: 1px;
  }
  .live-dot {
    width: 6px;
    height: 6px;
    border-radius: 50%;
    background: #10b981;
    box-shadow: 0 0 8px rgba(16, 185, 129, 0.75);
  }

  /* Segmented Tabs (Matches SwiftUI Popover) */
  .seg-group {
    display: inline-flex;
    align-items: center;
    gap: 3px;
    padding: 4px;
    border-radius: 12px;
    background: var(--bg-pill);
    border: 1px solid var(--border);
  }
  .seg-btn {
    appearance: none;
    border: 0;
    background: transparent;
    color: var(--text-secondary);
    font: inherit;
    font-size: 12.5px;
    font-weight: 600;
    padding: 6px 12px;
    border-radius: 8.5px;
    cursor: pointer;
    display: inline-flex;
    align-items: center;
    gap: 6px;
    transition: all 0.16s ease;
    white-space: nowrap;
  }
  .seg-btn:hover { color: var(--text-primary); background: rgba(255, 255, 255, 0.04); }
  .seg-btn.active {
    color: var(--text-primary);
    background: var(--bg-pill-active);
    box-shadow: 0 2px 8px rgba(0, 0, 0, 0.14);
  }
  .seg-dot { width: 7px; height: 7px; border-radius: 50%; }
  .seg-badge {
    font-size: 10.5px;
    font-weight: 700;
    padding: 1px 5.5px;
    border-radius: 999px;
    background: rgba(255, 255, 255, 0.09);
    color: var(--text-secondary);
  }
  .seg-btn.active .seg-badge { color: var(--text-primary); }

  .toolbar-right {
    display: flex;
    align-items: center;
    gap: 8px;
    flex-wrap: wrap;
  }
  .range-group .seg-btn { font-size: 12px; padding: 5px 10px; }
  .icon-btn {
    appearance: none;
    border: 1px solid var(--border);
    background: var(--bg-pill);
    color: var(--text-secondary);
    height: 32px;
    padding: 0 11px;
    border-radius: 9px;
    font: inherit;
    font-size: 12px;
    font-weight: 600;
    cursor: pointer;
    display: inline-flex;
    align-items: center;
    gap: 5px;
    transition: all 0.16s ease;
  }
  .icon-btn:hover { color: var(--text-primary); border-color: var(--border-strong); background: var(--bg-pill-active); }
  .icon-btn.primary {
    background: linear-gradient(135deg, var(--accent), var(--accent-2));
    color: #fff;
    border-color: transparent;
  }
  .icon-btn.primary:hover { filter: brightness(1.08); }
  .icon-btn.danger { color: #f87171; }
  .icon-btn.danger:hover { background: rgba(239, 68, 68, 0.14); border-color: rgba(239, 68, 68, 0.35); }
  .spin { animation: spin 0.9s linear infinite; }
  @keyframes spin { from { transform: rotate(0deg); } to { transform: rotate(360deg); } }

  /* Main Container */
  .container {
    position: relative;
    z-index: 1;
    max-width: 1220px;
    margin: 0 auto;
    padding: 22px 24px 54px;
    display: flex;
    flex-direction: column;
    gap: 18px;
  }

  /* Frosted Cards */
  .card {
    background: var(--bg-card);
    backdrop-filter: blur(24px) saturate(160%);
    -webkit-backdrop-filter: blur(24px) saturate(160%);
    border: 1px solid var(--border);
    border-radius: var(--radius-xl);
    box-shadow: var(--shadow-card);
    padding: 18px 20px;
    transition: border-color 0.2s ease, transform 0.2s ease;
  }
  .card.clickable { cursor: pointer; }
  .card.clickable:hover { border-color: var(--border-strong); transform: translateY(-2px); }

  .section-head {
    display: flex;
    align-items: center;
    justify-content: space-between;
    gap: 12px;
    margin-bottom: 14px;
    flex-wrap: wrap;
  }
  .section-title {
    font-size: 13.5px;
    font-weight: 700;
    color: var(--text-primary);
    display: flex;
    align-items: center;
    gap: 8px;
  }
  .section-sub { font-size: 11.5px; color: var(--text-tertiary); }

  .pill {
    display: inline-flex;
    align-items: center;
    gap: 5px;
    font-size: 10.5px;
    font-weight: 600;
    padding: 3px 8px;
    border-radius: 999px;
    background: var(--bg-pill);
    color: var(--text-secondary);
    border: 1px solid var(--border);
  }

  /* Grids */
  .kpi-grid { display: grid; grid-template-columns: repeat(4, minmax(0, 1fr)); gap: 14px; }
  .provider-grid { display: grid; grid-template-columns: repeat(3, minmax(0, 1fr)); gap: 16px; }
  .two-col { display: grid; grid-template-columns: 1.45fr 1fr; gap: 16px; }
  .equal-two { display: grid; grid-template-columns: repeat(2, minmax(0, 1fr)); gap: 16px; }
  .harness-grid { display: grid; grid-template-columns: repeat(auto-fill, minmax(290px, 1fr)); gap: 14px; }

  @media (max-width: 1024px) {
    .kpi-grid { grid-template-columns: repeat(2, minmax(0, 1fr)); }
    .provider-grid { grid-template-columns: 1fr; }
    .two-col, .equal-two { grid-template-columns: 1fr; }
  }
  @media (max-width: 640px) {
    .kpi-grid { grid-template-columns: 1fr; }
    .topbar-inner { padding: 10px 14px; }
    .container { padding: 14px 14px 40px; }
  }

  /* KPI Card */
  .kpi-label { font-size: 12px; color: var(--text-secondary); font-weight: 500; }
  .kpi-value {
    font-size: 30px;
    font-weight: 750;
    letter-spacing: -0.03em;
    margin: 6px 0 4px;
    line-height: 1.1;
  }
  .kpi-meta { font-size: 11.5px; color: var(--text-tertiary); display: flex; align-items: center; gap: 8px; flex-wrap: wrap; }

  .ratio-bar {
    height: 6px;
    border-radius: 999px;
    background: var(--ring-track);
    overflow: hidden;
    display: flex;
    margin-top: 10px;
    gap: 1.5px;
  }
  .ratio-seg { height: 100%; border-radius: 999px; transition: width 0.35s ease; }

  /* Provider Quota Card & Animated SVG Rings */
  .provider-head {
    display: flex;
    align-items: center;
    justify-content: space-between;
    margin-bottom: 14px;
  }
  .provider-id { display: flex; align-items: center; gap: 9px; }
  .provider-orb {
    width: 10px;
    height: 10px;
    border-radius: 50%;
  }
  .provider-name { font-size: 15px; font-weight: 700; }
  .provider-sub { font-size: 11px; color: var(--text-tertiary); }

  .rings-row {
    display: grid;
    grid-template-columns: repeat(2, minmax(0, 1fr));
    gap: 12px;
  }
  .ring-box {
    background: rgba(127, 138, 168, 0.055);
    border: 1px solid var(--border);
    border-radius: 14px;
    padding: 12px;
    display: flex;
    align-items: center;
    gap: 12px;
  }
  .ring-svg-wrap { position: relative; width: 58px; height: 58px; flex-shrink: 0; }
  .ring-svg-wrap.lg { width: 78px; height: 78px; }
  .ring-center {
    position: absolute;
    inset: 0;
    display: grid;
    place-items: center;
    font-size: 14px;
    font-weight: 750;
  }
  .ring-svg-wrap.lg .ring-center { font-size: 18px; }
  .ring-info { min-width: 0; flex: 1; }
  .ring-title { font-size: 12px; font-weight: 650; color: var(--text-primary); }
  .ring-reset { font-size: 11px; color: var(--text-tertiary); margin-top: 2px; }
  .ring-budget { font-size: 11px; color: var(--text-secondary); margin-top: 5px; font-weight: 500; }

  .provider-foot {
    margin-top: 12px;
    padding-top: 10px;
    border-top: 1px solid var(--border);
    display: flex;
    align-items: center;
    justify-content: space-between;
    font-size: 12px;
    color: var(--text-secondary);
  }

  /* Interactive Hover-Scrubbing Bar Chart */
  .chart-hero {
    display: flex;
    align-items: flex-end;
    justify-content: space-between;
    gap: 16px;
    margin-bottom: 16px;
    flex-wrap: wrap;
  }
  .hero-usd {
    font-size: 40px;
    font-weight: 800;
    letter-spacing: -0.035em;
    line-height: 1.05;
    transition: color 0.15s ease;
  }
  .hero-sub { font-size: 12px; color: var(--text-tertiary); margin-top: 5px; }
  .hero-stats { text-align: right; font-size: 12.5px; color: var(--text-secondary); display: flex; flex-direction: column; gap: 4px; }
  .hero-stats strong { color: var(--text-primary); font-weight: 700; }

  .bar-chart {
    height: 184px;
    display: flex;
    align-items: stretch;
    gap: 6px;
    padding: 8px 4px 4px;
    position: relative;
  }
  .bar-col {
    flex: 1;
    display: flex;
    flex-direction: column;
    justify-content: flex-end;
    align-items: center;
    position: relative;
    cursor: crosshair;
    border-radius: 8px;
    padding: 6px 3px 2px;
    transition: background 0.12s ease;
  }
  .bar-col.hovered { background: rgba(255, 255, 255, 0.065); }
  html[data-theme="light"] .bar-col.hovered { background: rgba(15, 23, 42, 0.055); }
  .bar-stack {
    width: 100%;
    max-width: 44px;
    display: flex;
    flex-direction: column-reverse;
    gap: 2px;
    border-radius: 6px;
    overflow: hidden;
    transition: opacity 0.14s ease, transform 0.14s ease;
  }
  .bar-chart.has-hover .bar-col:not(.hovered) .bar-stack { opacity: 0.34; }
  .bar-col.hovered .bar-stack { transform: scaleY(1.02); transform-origin: bottom; }
  .bar-fill {
    width: 100%;
    border-radius: 5px;
    min-height: 3px;
    transition: height 0.35s cubic-bezier(0.22, 1, 0.36, 1);
  }
  .bar-empty {
    width: 100%;
    max-width: 44px;
    height: 4px;
    border-radius: 3px;
    background: var(--bar-empty);
  }

  .chart-axis {
    display: flex;
    align-items: center;
    justify-content: space-between;
    font-size: 11.5px;
    color: var(--text-tertiary);
    margin-top: 8px;
    padding: 0 4px;
    min-height: 20px;
  }
  .chart-legend {
    display: flex;
    align-items: center;
    gap: 12px;
    flex-wrap: wrap;
    font-size: 11.5px;
    color: var(--text-secondary);
  }
  .legend-item { display: inline-flex; align-items: center; gap: 5px; }

  /* Model Table */
  .model-list { display: flex; flex-direction: column; gap: 10px; }
  .model-row {
    display: grid;
    grid-template-columns: minmax(140px, 1.4fr) 1.3fr auto auto;
    align-items: center;
    gap: 12px;
    padding: 9px 11px;
    border-radius: 11px;
    background: rgba(127, 138, 168, 0.045);
    border: 1px solid var(--border);
  }
  .model-name-wrap { display: flex; align-items: center; gap: 8px; min-width: 0; }
  .model-tag {
    font-size: 10px;
    font-weight: 700;
    padding: 2px 6px;
    border-radius: 6px;
    flex-shrink: 0;
  }
  .model-name {
    font-size: 12.5px;
    font-weight: 600;
    white-space: nowrap;
    overflow: hidden;
    text-overflow: ellipsis;
  }
  .model-bar-track {
    height: 7px;
    border-radius: 999px;
    background: var(--ring-track);
    overflow: hidden;
  }
  .model-bar-fill { height: 100%; border-radius: 999px; }
  .model-usd { font-size: 13px; font-weight: 700; text-align: right; min-width: 68px; }
  .model-tok { font-size: 11.5px; color: var(--text-tertiary); text-align: right; min-width: 66px; white-space: nowrap; }

  /* Token Composition */
  .comp-grid { display: grid; grid-template-columns: repeat(3, minmax(0, 1fr)); gap: 10px; margin-top: 12px; }
  .comp-tile {
    padding: 10px 12px;
    border-radius: 12px;
    background: rgba(127, 138, 168, 0.05);
    border: 1px solid var(--border);
  }
  .comp-tile .k { font-size: 11px; color: var(--text-tertiary); display: flex; align-items: center; gap: 6px; }
  .comp-tile .v { font-size: 17px; font-weight: 700; margin-top: 4px; }
  .comp-tile .p { font-size: 11px; color: var(--text-secondary); margin-top: 2px; }

  /* External Harness Form & Code Blocks */
  .preset-row { display: flex; gap: 6px; flex-wrap: wrap; margin-bottom: 14px; }
  .preset-chip {
    appearance: none;
    border: 1px solid var(--border);
    background: var(--bg-pill);
    color: var(--text-secondary);
    padding: 5px 10px;
    border-radius: 999px;
    font: inherit;
    font-size: 11.5px;
    font-weight: 600;
    cursor: pointer;
    display: inline-flex;
    align-items: center;
    gap: 6px;
    transition: all 0.14s ease;
  }
  .preset-chip:hover { color: var(--text-primary); border-color: var(--border-strong); background: var(--bg-pill-active); }

  .form-grid { display: grid; grid-template-columns: repeat(2, minmax(0, 1fr)); gap: 11px; }
  .field { display: flex; flex-direction: column; gap: 5px; }
  .field.full { grid-column: 1 / -1; }
  .field label { font-size: 11.5px; font-weight: 600; color: var(--text-secondary); }
  .field input, .field textarea {
    width: 100%;
    padding: 8px 10px;
    border-radius: 9px;
    border: 1px solid var(--border);
    background: var(--bg-input);
    color: var(--text-primary);
    font: inherit;
    font-size: 12.5px;
    outline: none;
    transition: border-color 0.15s ease;
  }
  .field input:focus, .field textarea:focus { border-color: var(--accent); }
  .swatch-row { display: flex; gap: 7px; align-items: center; margin-top: 2px; }
  .swatch {
    width: 22px; height: 22px; border-radius: 50%; border: 2px solid transparent; cursor: pointer;
  }
  .swatch.active { border-color: var(--text-primary); transform: scale(1.1); }

  .code-box {
    position: relative;
    background: rgba(10, 12, 20, 0.72);
    border: 1px solid var(--border);
    border-radius: 12px;
    padding: 12px 14px;
    font-family: ui-monospace, SFMono-Regular, Menlo, Monaco, Consolas, monospace;
    font-size: 11.5px;
    line-height: 1.55;
    color: #cbd5e1;
    overflow-x: auto;
    white-space: pre;
  }
  html[data-theme="light"] .code-box { background: #1e293b; color: #e2e8f0; }

  .toast {
    position: fixed;
    bottom: 22px;
    right: 22px;
    z-index: 60;
    padding: 10px 15px;
    border-radius: 12px;
    background: rgba(16, 20, 32, 0.92);
    color: #f8fafc;
    border: 1px solid rgba(255, 255, 255, 0.14);
    box-shadow: 0 10px 28px rgba(0, 0, 0, 0.35);
    font-size: 12.5px;
    font-weight: 600;
    opacity: 0;
    transform: translateY(8px);
    pointer-events: none;
    transition: all 0.2s ease;
  }
  .toast.show { opacity: 1; transform: translateY(0); }

  .empty-state {
    text-align: center;
    padding: 36px 20px;
    color: var(--text-tertiary);
    font-size: 13px;
  }
  .footer-note {
    display: flex;
    align-items: center;
    justify-content: space-between;
    font-size: 11.5px;
    color: var(--text-tertiary);
    padding: 6px 4px;
    flex-wrap: wrap;
    gap: 10px;
  }
</style>
</head>
<body>
<div class="ambient" id="ambient"></div>

<header class="topbar">
  <div class="topbar-inner">
    <div class="brand">
      <div class="brand-mark" aria-hidden="true">
        <svg width="16" height="14" viewBox="0 0 16 14" fill="none">
          <rect x="1" y="2" width="14" height="4" rx="2" fill="rgba(255,255,255,0.35)"/>
          <rect x="1" y="2" width="10.5" height="4" rx="2" fill="#ffffff"/>
          <rect x="1" y="8.5" width="14" height="3" rx="1.5" fill="rgba(255,255,255,0.35)"/>
          <rect x="1" y="8.5" width="8" height="3" rx="1.5" fill="#ffffff"/>
        </svg>
      </div>
      <div>
        <div class="brand-title">ai额度计</div>
        <div class="brand-sub"><span class="live-dot"></span><span id="statusText">本地实时 · 127.0.0.1</span></div>
      </div>
    </div>

    <nav class="seg-group" id="providerTabs" aria-label="AI 平台切换"></nav>

    <div class="toolbar-right">
      <div class="seg-group range-group" id="rangeTabs" aria-label="统计周期"></div>
      <button class="icon-btn" id="refreshBtn" title="立即刷新全平台额度与本地日志">
        <svg id="refreshIcon" width="13" height="13" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round"><path d="M21 12a9 9 0 1 1-2.64-6.36"/><polyline points="21 3 21 9 15 9"/></svg>
        刷新
      </button>
      <button class="icon-btn" id="themeBtn" title="切换深色 / 浅色外观">外观</button>
    </div>
  </div>
</header>

<main class="container" id="app">
  <div class="card empty-state">正在读取本机 Codex、Claude、Antigravity 与外部 AI 数据…</div>
</main>

<div class="toast" id="toast"></div>

<script>
(() => {
  const RANGES = [
    { id: 'currentCycle', label: '当前周期' },
    { id: 'day', label: '今日' },
    { id: 'week', label: '一周' },
    { id: 'month', label: '一月' },
    { id: 'all', label: '全部' },
  ];

  const ACCENTS = {
    overview: { a: '#38bdf8', b: '#818cf8', glow: 'rgba(56, 189, 248, 0.16)' },
    codex:    { a: '#10b981', b: '#14b8a6', glow: 'rgba(16, 185, 129, 0.16)' },
    claude:   { a: '#e6804d', b: '#f59e0b', glow: 'rgba(230, 128, 77, 0.16)' },
    agy:      { a: '#8b5cf6', b: '#3b82f6', glow: 'rgba(139, 92, 246, 0.18)' },
    harnesses:{ a: '#38bdf8', b: '#06b6d4', glow: 'rgba(6, 182, 212, 0.16)' },
  };

  const HARNESS_PRESETS = [
    { id: 'cursor', name: 'Cursor', shortName: 'Cursor', symbol: 'cursorarrow.rays', accentHex: '#38BDF8', primaryLabel: '本月快问', primaryRemainingPercent: 78, secondaryLabel: '慢速池', secondaryRemainingPercent: 95, spendUSD: 12.5, budgetUSD: 20, note: 'Cursor Pro 订阅额度' },
    { id: 'opencode', name: 'OpenCode', shortName: 'OC', symbol: 'terminal', accentHex: '#22C55E', primaryLabel: '周额度', primaryRemainingPercent: 86, secondaryLabel: '日预算', secondaryRemainingPercent: 92, spendUSD: 6.4, budgetUSD: 30, note: 'OpenCode CLI Harness' },
    { id: 'windsurf', name: 'Windsurf', shortName: 'WS', symbol: 'wind', accentHex: '#14B8A6', primaryLabel: 'Flow 积分', primaryRemainingPercent: 72, secondaryLabel: '', secondaryRemainingPercent: null, spendUSD: 8.0, budgetUSD: 15, note: 'Windsurf Cascade Credits' },
    { id: 'copilot', name: 'GitHub Copilot', shortName: 'Copilot', symbol: 'chevron.left.forwardslash.chevron.right', accentHex: '#A855F7', primaryLabel: '高级请求', primaryRemainingPercent: 84, secondaryLabel: '', secondaryRemainingPercent: null, spendUSD: 10.0, budgetUSD: 19, note: 'GitHub Copilot Pro' },
    { id: 'deepseek', name: 'DeepSeek API', shortName: 'DS', symbol: 'sparkles', accentHex: '#3B82F6', primaryLabel: '余额比例', primaryRemainingPercent: 68, secondaryLabel: '', secondaryRemainingPercent: null, spendUSD: 14.2, budgetUSD: 45, note: 'DeepSeek 官方 API 余额' },
    { id: 'custom-ai', name: '自定义模型 / Harness', shortName: 'AI', symbol: 'cpu', accentHex: '#F59E0B', primaryLabel: '主额度', primaryRemainingPercent: 90, secondaryLabel: '', secondaryRemainingPercent: null, spendUSD: 0, budgetUSD: 50, note: '通过脚本或本页面随时更新' },
  ];

  const SWATCHES = ['#38BDF8', '#22C55E', '#F59E0B', '#A855F7', '#EC4899', '#14B8A6', '#F97316'];

  const qs = new URLSearchParams(location.search);
  const initialTabParam = qs.get('tab');
  const state = {
    tab: ['overview', 'codex', 'claude', 'agy', 'harnesses'].includes(initialTabParam) ? initialTabParam : 'overview',
    range: ['currentCycle', 'day', 'week', 'month', 'all'].includes(qs.get('range')) ? qs.get('range') : 'currentCycle',
    costScope: ['currentAccount', 'allAccounts'].includes(qs.get('scope')) ? qs.get('scope') : 'currentAccount',
    selectedAccounts: {
      codex: qs.get('codexAccount') || '',
      claude: qs.get('claudeAccount') || '',
      agy: qs.get('agyAccount') || '',
    },
    data: null,
    loading: false,
    hoveredBucket: null,
    editingHarnessId: null,
    form: { ...HARNESS_PRESETS[0], tokens: '', requests: '' },
  };

  // Theme init
  const savedTheme = localStorage.getItem('aiQuotaTheme');
  const preferredTheme = savedTheme || (matchMedia('(prefers-color-scheme: light)').matches ? 'light' : 'dark');
  applyTheme(preferredTheme);

  function applyTheme(theme) {
    document.documentElement.setAttribute('data-theme', theme);
    localStorage.setItem('aiQuotaTheme', theme);
    document.getElementById('themeBtn').textContent = theme === 'dark' ? '浅色' : '深色';
  }

  function applyAccent(tab) {
    const c = ACCENTS[tab] || ACCENTS.overview;
    const r = document.documentElement.style;
    r.setProperty('--accent', c.a);
    r.setProperty('--accent-2', c.b);
    r.setProperty('--glow', c.glow);
  }

  function esc(str) {
    return String(str ?? '')
      .replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;')
      .replace(/"/g, '&quot;').replace(/'/g, '&#39;');
  }

  function safeHex(hex, fallback = '#38bdf8') {
    return /^#[0-9a-fA-F]{6}$/.test(String(hex || '').trim()) ? hex.trim() : fallback;
  }

  function fmtUSD(v) {
    if (v == null || !isFinite(v)) return '—';
    if (v >= 1000) return '$' + v.toFixed(0).replace(/\B(?=(\d{3})+(?!\d))/g, ',');
    if (v >= 100) return '$' + v.toFixed(1);
    return '$' + v.toFixed(2);
  }

  function fmtTokens(n) {
    if (n == null || !isFinite(n)) return '0';
    if (n >= 1e9) return (n / 1e9).toFixed(2) + 'B';
    if (n >= 1e6) return (n / 1e6).toFixed(1) + 'M';
    if (n >= 1e3) return (n / 1e3).toFixed(1) + 'K';
    return String(Math.round(n));
  }

  function fmtInt(n) {
    return Number(n || 0).toLocaleString('en-US');
  }

  function fmtPct(v) {
    if (v == null || !isFinite(v)) return '—';
    return Math.round(v) + '%';
  }

  function fmtTTFT(ms, estimated) {
    if (ms == null || !isFinite(ms) || ms < 0) return '—';
    const text = (ms / 1000).toFixed(1) + 's';
    return estimated ? '≈' + text : text;
  }

  function fmtTPS(tps, estimated, compact) {
    if (tps == null || !isFinite(tps) || tps <= 0) return '—';
    const num = tps >= 1 ? String(Math.round(tps)) : tps.toFixed(1);
    const unit = compact ? 'tps' : 'tok/s';
    return (estimated ? '≈' : '') + num + ' ' + unit;
  }

  function fmtModelSpeedTag(m) {
    const parts = [];
    if (m.ttftMedianMs != null) parts.push('首字 ' + fmtTTFT(m.ttftMedianMs, m.isTimingEstimated));
    if (m.tps != null) parts.push(fmtTPS(m.tps, m.isTimingEstimated, true));
    return parts.join(' · ');
  }

  function fmtCountdown(iso) {
    if (!iso) return '—';
    const diff = (new Date(iso).getTime() - Date.now()) / 1000;
    if (!isFinite(diff) || diff <= 0) return '即将重置';
    const d = Math.floor(diff / 86400);
    const h = Math.floor((diff % 86400) / 3600);
    const m = Math.floor((diff % 3600) / 60);
    if (d > 0) return `${d}天 ${h}小时后重置`;
    if (h > 0) return `${h}小时 ${m}分后重置`;
    return `${Math.max(1, m)}分钟后重置`;
  }

  function fmtShortDate(iso) {
    if (!iso) return '';
    const d = new Date(iso);
    if (isNaN(d.getTime())) return '';
    const pad = n => String(n).padStart(2, '0');
    return `${d.getMonth() + 1}/${d.getDate()} ${pad(d.getHours())}:${pad(d.getMinutes())}`;
  }

  function healthColors(rem, a, b) {
    if (rem == null) return [a, b];
    if (rem <= 15) return ['#ef4444', '#f97316'];
    if (rem <= 35) return ['#f59e0b', '#fbbf24'];
    return [a, b];
  }

  let ringCounter = 0;
  function renderRingSVG(percent, a, b, size = 58, stroke = 5.5) {
    const id = 'rg' + (++ringCounter);
    const r = (size - stroke) / 2;
    const c = 2 * Math.PI * r;
    const frac = percent == null ? 0 : Math.max(0, Math.min(1, percent / 100));
    const offset = c * (1 - frac);
    const [c1, c2] = healthColors(percent, a, b);
    const label = percent == null ? '—' : String(Math.round(percent));
    return `
      <div class="ring-svg-wrap ${size >= 70 ? 'lg' : ''}">
        <svg width="${size}" height="${size}" viewBox="0 0 ${size} ${size}">
          <defs>
            <linearGradient id="${id}" x1="0%" y1="0%" x2="100%" y2="100%">
              <stop offset="0%" stop-color="${c1}" />
              <stop offset="100%" stop-color="${c2}" />
            </linearGradient>
          </defs>
          <circle cx="${size/2}" cy="${size/2}" r="${r}" fill="none" stroke="var(--ring-track)" stroke-width="${stroke}" />
          ${percent != null ? `<circle cx="${size/2}" cy="${size/2}" r="${r}" fill="none" stroke="url(#${id})" stroke-width="${stroke}" stroke-linecap="round" stroke-dasharray="${c.toFixed(2)}" stroke-dashoffset="${offset.toFixed(2)}" transform="rotate(-90 ${size/2} ${size/2})" />` : ''}
        </svg>
        <div class="ring-center mono">${label}${percent != null ? '<span style="font-size:0.55em;opacity:0.65;margin-left:1px">%</span>' : ''}</div>
      </div>`;
  }

  function showToast(msg) {
    const el = document.getElementById('toast');
    el.textContent = msg;
    el.classList.add('show');
    clearTimeout(showToast._t);
    showToast._t = setTimeout(() => el.classList.remove('show'), 2600);
  }

  function renderNav() {
    const providers = state.data?.providers || [];
    const byId = Object.fromEntries(providers.map(p => [p.id, p]));
    const harnessCount = (state.data?.harnesses || []).length;

    const tabs = [
      { id: 'overview', label: '全部总览', color: '#38bdf8', badge: null },
      { id: 'codex', label: 'Codex', color: '#10b981', badge: fmtPct(byId.codex?.weekly?.remaining ?? byId.codex?.fiveHour?.remaining) },
      { id: 'claude', label: 'Claude', color: '#e6804d', badge: fmtPct(byId.claude?.weekly?.remaining ?? byId.claude?.fiveHour?.remaining) },
      { id: 'agy', label: 'AGY', color: '#8b5cf6', badge: fmtPct(byId.agy?.weekly?.remaining ?? byId.agy?.fiveHour?.remaining) },
      { id: 'harnesses', label: '其他 AI 接入', color: '#06b6d4', badge: harnessCount > 0 ? String(harnessCount) : '+' },
    ];

    const pEl = document.getElementById('providerTabs');
    pEl.innerHTML = tabs.map(t => `
      <button class="seg-btn ${state.tab === t.id ? 'active' : ''}" data-tab="${t.id}">
        <span class="seg-dot" style="background:${t.color}"></span>
        <span>${t.label}</span>
        ${t.badge ? `<span class="seg-badge mono">${t.badge}</span>` : ''}
      </button>
    `).join('');
    pEl.querySelectorAll('button').forEach(btn => {
      btn.onclick = () => {
        state.tab = btn.dataset.tab;
        state.hoveredBucket = null;
        applyAccent(state.tab);
        updateURL();
        renderAll();
      };
    });

    const rEl = document.getElementById('rangeTabs');
    rEl.innerHTML = RANGES.map(r => `
      <button class="seg-btn ${state.range === r.id ? 'active' : ''}" data-range="${r.id}">${r.label}</button>
    `).join('');
    rEl.querySelectorAll('button').forEach(btn => {
      btn.onclick = () => {
        if (state.range === btn.dataset.range) return;
        state.range = btn.dataset.range;
        state.hoveredBucket = null;
        updateURL();
        fetchOverview(false);
      };
    });
  }

  function updateURL() {
    const url = new URL(location.href);
    url.searchParams.set('tab', state.tab);
    url.searchParams.set('range', state.range);
    history.replaceState(null, '', url.toString());
  }

  async function fetchOverview(force = false) {
    state.loading = true;
    document.getElementById('refreshIcon').classList.add('spin');
    document.getElementById('statusText').textContent = '正在扫描本机日志…';
    try {
      const params = new URLSearchParams({
        range: state.range,
        force: force ? '1' : '0',
        scope: state.costScope,
      });
      if (state.selectedAccounts.codex) params.set('codexAccount', state.selectedAccounts.codex);
      if (state.selectedAccounts.claude) params.set('claudeAccount', state.selectedAccounts.claude);
      if (state.selectedAccounts.agy) params.set('agyAccount', state.selectedAccounts.agy);
      const res = await fetch(`/api/overview?${params.toString()}`);
      if (!res.ok) throw new Error('HTTP ' + res.status);
      state.data = await res.json();
      if (state.data.costScope) state.costScope = state.data.costScope;
      document.getElementById('statusText').textContent = `本地实时 · 更新于 ${fmtShortDate(state.data.generatedAt)}`;
      renderAll();
    } catch (err) {
      document.getElementById('statusText').textContent = '连接异常';
      showToast('刷新失败：' + err.message);
    } finally {
      state.loading = false;
      document.getElementById('refreshIcon').classList.remove('spin');
    }
  }

  function renderAll() {
    applyAccent(state.tab);
    renderNav();
    const app = document.getElementById('app');
    if (!state.data) return;

    if (state.tab === 'overview') {
      app.innerHTML = renderOverviewView(state.data);
      bindOverviewEvents(state.data);
    } else if (state.tab === 'harnesses') {
      app.innerHTML = renderHarnessesView(state.data);
      bindHarnessEvents();
    } else {
      const provider = state.data.providers.find(p => p.id === state.tab);
      if (provider) {
        app.innerHTML = renderProviderDetailView(provider, state.data);
        bindProviderDetailEvents(provider);
      }
    }
  }

  // MARK: - Overview View (All AI Combined)

  function renderOverviewView(data) {
    const providers = data.providers || [];
    const harnesses = data.harnesses || [];
    const rangeLabel = (RANGES.find(r => r.id === state.range) || RANGES[0]).label;

    const builtinUSD = providers.reduce((s, p) => s + (p.usage?.usd || 0), 0);
    const harnessUSD = harnesses.reduce((s, h) => s + (h.spendUSD || 0), 0);
    const totalUSD = builtinUSD + harnessUSD;
    const totalTokens = providers.reduce((s, p) => s + (p.usage?.totalTokens || 0), 0)
      + harnesses.reduce((s, h) => s + (h.tokens || 0), 0);
    const totalReqs = providers.reduce((s, p) => s + (p.usage?.requests || 0), 0)
      + harnesses.reduce((s, h) => s + (h.requests || 0), 0);
    const totalInput = providers.reduce((s, p) => s + (p.usage?.inputTokens || 0), 0);
    const totalCached = providers.reduce((s, p) => s + (p.usage?.cachedTokens || 0), 0);
    const cacheRate = (totalInput + totalCached) > 0 ? Math.round((totalCached / (totalInput + totalCached)) * 100) : null;

    const shareSegs = providers.map(p => ({
      color: p.accent,
      pct: totalUSD > 0 ? ((p.usage?.usd || 0) / totalUSD) * 100 : 0,
      label: p.shortTitle,
      usd: p.usage?.usd || 0,
    }));
    if (harnessUSD > 0) {
      shareSegs.push({ color: '#38bdf8', pct: (harnessUSD / totalUSD) * 100, label: '外部 AI', usd: harnessUSD });
    }

    // Combined stacked buckets (aligned for day/week/month/all; for currentCycle each provider has its own reset window)
    const isSharedTimeline = state.range !== 'currentCycle';
    const bucketCount = Math.max(...providers.map(p => (p.usage?.buckets || []).length), 0);
    const combinedBuckets = [];
    if (isSharedTimeline && bucketCount > 0) {
      const refBuckets = providers.find(p => (p.usage?.buckets || []).length === bucketCount)?.usage?.buckets || [];
      for (let i = 0; i < bucketCount; i++) {
        const parts = providers.map(p => {
          const b = p.usage?.buckets?.[i];
          return { id: p.id, name: p.shortTitle, color: p.accent, usd: b?.usd || 0, tokens: b?.tokens || 0, requests: b?.requests || 0 };
        });
        combinedBuckets.push({
          label: refBuckets[i]?.label || '',
          rangeLabel: refBuckets[i]?.rangeLabel || '',
          usd: parts.reduce((s, x) => s + x.usd, 0),
          tokens: parts.reduce((s, x) => s + x.tokens, 0),
          requests: parts.reduce((s, x) => s + x.requests, 0),
          parts,
        });
      }
    }

    // Unified Model Ranking across Codex + Claude + AGY
    const allModels = [];
    for (const p of providers) {
      for (const m of (p.usage?.models || [])) {
        allModels.push({
          provider: p.shortTitle,
          color: p.accent,
          name: m.shortName || m.name,
          usd: m.usd,
          tokens: m.tokens,
          ttftMedianMs: m.ttftMedianMs,
          tps: m.tps,
          isTimingEstimated: m.isTimingEstimated,
        });
      }
    }
    allModels.sort((a, b) => (b.usd !== a.usd ? b.usd - a.usd : b.tokens - a.tokens));
    const topModels = allModels.slice(0, 10);
    const maxModelUSD = Math.max(...topModels.map(m => m.usd), 0.0001);

    return `
      <!-- KPI Row -->
      <section class="kpi-grid">
        <div class="card">
          <div class="kpi-label">${rangeLabel} · 全平台估算成本</div>
          <div class="kpi-value mono">${fmtUSD(totalUSD)}</div>
          <div class="kpi-meta mono">
            ${shareSegs.filter(s => s.usd > 0).map(s => `<span><span style="color:${s.color}">●</span> ${esc(s.label)} ${fmtUSD(s.usd)}</span>`).join('') || '<span>暂无花费记录</span>'}
          </div>
          <div class="ratio-bar">
            ${shareSegs.filter(s => s.pct > 0.4).map(s => `<div class="ratio-seg" style="width:${s.pct.toFixed(1)}%;background:${s.color}"></div>`).join('')}
          </div>
        </div>

        <div class="card">
          <div class="kpi-label">${rangeLabel} · Token 总消耗</div>
          <div class="kpi-value mono">${fmtTokens(totalTokens)}</div>
          <div class="kpi-meta mono">
            ${cacheRate != null ? `<span class="pill">缓存命中 ${cacheRate}%</span>` : ''}
            <span>缓存 ${fmtTokens(totalCached)}</span>
          </div>
        </div>

        <div class="card">
          <div class="kpi-label">${rangeLabel} · API / 对话请求</div>
          <div class="kpi-value mono">${fmtInt(totalReqs)}</div>
          <div class="kpi-meta mono">
            ${providers.map(p => `<span>${esc(p.shortTitle)} ${fmtInt(p.usage?.requests || 0)}</span>`).join(' · ')}
          </div>
        </div>

        <div class="card clickable" id="kpiHarnessesCard">
          <div class="kpi-label">已接入 AI 平台</div>
          <div class="kpi-value mono">${3 + harnesses.length} <span style="font-size:14px;font-weight:600;color:var(--text-tertiary)">个</span></div>
          <div class="kpi-meta">
            <span>内置 3 平台</span> · <span style="color:var(--accent)">外部接入 ${harnesses.length} 个 →</span>
          </div>
        </div>
      </section>

      <!-- 3 Built-in Platform Quota Ring Cards -->
      <section class="provider-grid">
        ${providers.map(p => renderProviderOverviewCard(p, rangeLabel)).join('')}
      </section>

      <!-- Interactive Chart + Unified Model Breakdown -->
      <section class="two-col">
        <div class="card" id="overviewChartCard">
          <div class="section-head">
            <div class="section-title">
              <span>${isSharedTimeline ? `${rangeLabel} · 多平台分时段消费` : '当前周期 · 各平台独立周期对比'}</span>
            </div>
            <div class="chart-legend">
              ${providers.map(p => `<span class="legend-item"><span class="seg-dot" style="background:${p.accent}"></span>${esc(p.shortTitle)}</span>`).join('')}
            </div>
          </div>

          ${isSharedTimeline ? renderStackedChartHTML(combinedBuckets, totalUSD, totalTokens, totalReqs, rangeLabel) : renderCurrentCycleComparisonHTML(providers)}
        </div>

        <div class="card">
          <div class="section-head">
            <div class="section-title">全平台模型花费排行</div>
            <span class="section-sub">${rangeLabel} · Top ${topModels.length}</span>
          </div>
          ${topModels.length === 0
            ? `<div class="empty-state">该时间段内暂无已标价模型记录</div>`
            : `<div class="model-list">
                ${topModels.map(m => {
                  const pct = totalUSD > 0 ? Math.round((m.usd / totalUSD) * 100) : 0;
                  const barW = Math.max(4, (m.usd / maxModelUSD) * 100);
                  const spdTag = fmtModelSpeedTag(m);
                  return `
                    <div class="model-row">
                      <div class="model-name-wrap">
                        <span class="model-tag" style="background:${m.color}22;color:${m.color}">${esc(m.provider)}</span>
                        <span class="model-name" title="${esc(m.name)}">${esc(m.name)}</span>
                      </div>
                      <div class="model-bar-track"><div class="model-bar-fill" style="width:${barW.toFixed(1)}%;background:${m.color}"></div></div>
                      <div class="model-usd mono">${fmtUSD(m.usd)}</div>
                      <div class="model-tok mono">${fmtTokens(m.tokens)} · ${pct}%${spdTag ? ` · ${esc(spdTag)}` : ''}</div>
                    </div>`;
                }).join('')}
              </div>`}
        </div>
      </section>

      <!-- External AI Quick Strip -->
      <section class="card">
        <div class="section-head">
          <div class="section-title">
            <span>其他 AI / Harness 扩展接入</span>
            <span class="pill mono">${harnesses.length} 个已接入</span>
          </div>
          <div style="display:flex;gap:8px;">
            <button class="icon-btn primary" id="goHarnessesBtn">+ 添加 / 管理其他 AI</button>
          </div>
        </div>
        ${harnesses.length === 0
          ? `<div style="display:flex;align-items:center;justify-content:space-between;gap:14px;flex-wrap:wrap;padding:6px 2px;">
              <div style="font-size:12.5px;color:var(--text-secondary);">
                支持接入 <strong>Cursor、OpenCode、Windsurf、GitHub Copilot、DeepSeek</strong> 或任意自定义 CLI / Agent Harness；配置后自动同步到菜单栏面板、本网页与桌面 2×2 小窗。
              </div>
              <button class="icon-btn" id="quickPresetCursorBtn">快速体验接入 Cursor 模板</button>
            </div>`
          : `<div class="harness-grid">${harnesses.map(h => renderHarnessCardHTML(h, false)).join('')}</div>`}
      </section>

      ${renderFooterHTML(data)}
    `;
  }

  function renderProviderOverviewCard(p, rangeLabel) {
    const startNote = p.usage?.periodStart
      ? (p.usage.isCustomStart ? `自 ${fmtShortDate(p.usage.periodStart)} 自定义起算` : `自 ${fmtShortDate(p.usage.periodStart)}`)
      : rangeLabel;
    return `
      <div class="card clickable" data-open-provider="${p.id}">
        <div class="provider-head">
          <div class="provider-id">
            <span class="provider-orb" style="background:${p.accent};box-shadow:0 0 10px ${p.accent}88"></span>
            <div>
              <div class="provider-name">${esc(p.title)}</div>
              <div class="provider-sub">${esc(p.subtitle)}</div>
            </div>
          </div>
          <div style="display:flex;gap:6px;align-items:center;flex-wrap:wrap;justify-content:flex-end;">
            ${(p.accounts || []).length > 0 ? (() => {
              const cur = p.accounts.find(a => a.id === p.viewingAccountId) || p.accounts[0];
              return cur ? `<span class="pill" title="${esc(cur.fullLabel)}">${cur.isActive ? '● ' : ''}${esc(cur.shortLabel)}${p.accounts.length > 1 ? ` (+${p.accounts.length - 1})` : ''}</span>` : '';
            })() : ''}
            ${p.plan ? `<span class="pill">${esc(p.plan)}</span>` : ''}
            <span style="font-size:11.5px;color:${p.accent};font-weight:600;">详情 →</span>
          </div>
        </div>

        <div class="rings-row">
          <div class="ring-box">
            ${renderRingSVG(p.fiveHour?.remaining, p.accent, p.accentSecondary, 56, 5.5)}
            <div class="ring-info">
              <div class="ring-title">5 小时窗口</div>
              <div class="ring-reset mono">${fmtCountdown(p.fiveHour?.resetsAt)}</div>
              <div class="ring-budget mono">已用 ${fmtUSD(p.fiveHour?.cycleUsedUSD || 0)}${p.fiveHour?.cycleMaxUSD ? ` / ${p.fiveHour.isMaxEstimated ? '约 ' : ''}${fmtUSD(p.fiveHour.cycleMaxUSD)}` : ''}</div>
            </div>
          </div>
          <div class="ring-box">
            ${renderRingSVG(p.weekly?.remaining, p.accent, p.accentSecondary, 56, 5.5)}
            <div class="ring-info">
              <div class="ring-title">每周周期</div>
              <div class="ring-reset mono">${fmtCountdown(p.weekly?.resetsAt)}</div>
              <div class="ring-budget mono">已用 ${fmtUSD(p.weekly?.cycleUsedUSD || 0)}${p.weekly?.cycleMaxUSD ? ` / ${p.weekly.isMaxEstimated ? '约 ' : ''}${fmtUSD(p.weekly.cycleMaxUSD)}` : ''}</div>
            </div>
          </div>
        </div>

        ${p.usage?.performance && (p.usage.performance.ttftMedianMs != null || p.usage.performance.tps != null) ? `
          <div style="margin-top:10px;padding:6px 10px;border-radius:9px;background:rgba(255,255,255,0.03);border:1px solid var(--border);display:flex;align-items:center;justify-content:space-between;gap:8px;font-size:11px;" class="mono">
            <span style="color:var(--text-secondary);">
              ${p.usage.performance.ttftMedianMs != null ? `首字 <strong style="color:var(--text-primary)">${fmtTTFT(p.usage.performance.ttftMedianMs, p.usage.performance.isEstimated)}</strong>` : ''}
              ${p.usage.performance.ttftMedianMs != null && p.usage.performance.tps != null ? ' · ' : ''}
              ${p.usage.performance.tps != null ? `速度 <strong style="color:${p.accent}">${fmtTPS(p.usage.performance.tps, p.usage.performance.isEstimated, false)}</strong>` : ''}
            </span>
            <span style="font-size:10px;color:var(--text-tertiary);">${p.usage.performance.isEstimated ? '日志估算' : '原生精确'}</span>
          </div>` : ''}

        <div class="provider-foot">
          <span class="mono" style="color:var(--text-tertiary);font-size:11px;">${esc(startNote)}</span>
          <span class="mono"><strong style="color:var(--text-primary)">${fmtUSD(p.usage?.usd || 0)}</strong> · ${fmtTokens(p.usage?.totalTokens || 0)}</span>
        </div>
      </div>`;
  }

  function renderStackedChartHTML(buckets, totalUSD, totalTokens, totalReqs, rangeLabel) {
    const peak = Math.max(...buckets.map(b => b.usd), 0.0001);
    const useTokens = buckets.every(b => b.usd <= 0) && totalTokens > 0;
    const peakTok = Math.max(...buckets.map(b => b.tokens), 1);

    return `
      <div class="chart-hero">
        <div>
          <div class="hero-usd mono" id="ovHeroVal">${useTokens ? fmtTokens(totalTokens) : fmtUSD(totalUSD)}</div>
          <div class="hero-sub mono" id="ovHeroSub">${rangeLabel} · 悬停任意柱子查看各平台分时段明细</div>
        </div>
        <div class="hero-stats mono" id="ovHeroStats">
          <div>Token <strong>${fmtTokens(totalTokens)}</strong></div>
          <div>请求 <strong>${fmtInt(totalReqs)} 次</strong></div>
        </div>
      </div>

      <div class="bar-chart" id="ovBarChart">
        ${buckets.map((b, i) => {
          const val = useTokens ? b.tokens : b.usd;
          const maxV = useTokens ? peakTok : peak;
          const totalH = val > 0 ? Math.max(10, Math.round((val / maxV) * 156)) : 0;
          const segs = val > 0 ? b.parts.filter(pt => (useTokens ? pt.tokens : pt.usd) > 0).map(pt => {
            const frac = (useTokens ? pt.tokens : pt.usd) / val;
            return `<div class="bar-fill" style="height:${Math.max(4, Math.round(totalH * frac))}px;background:${pt.color}"></div>`;
          }).join('') : '';
          return `
            <div class="bar-col" data-bidx="${i}">
              ${val > 0 ? `<div class="bar-stack">${segs}</div>` : `<div class="bar-empty"></div>`}
            </div>`;
        }).join('')}
      </div>

      <div class="chart-axis mono">
        <span id="ovAxisLeft">${esc(buckets[0]?.label || '')}</span>
        <span id="ovAxisMid" style="color:var(--text-secondary)">悬停柱子查看分时段金额与平台占比</span>
        <span id="ovAxisRight">${esc(buckets[buckets.length - 1]?.label || '')}</span>
      </div>`;
  }

  function renderCurrentCycleComparisonHTML(providers) {
    const maxUSD = Math.max(...providers.map(p => p.usage?.usd || 0), 0.01);
    return `
      <div style="font-size:12px;color:var(--text-tertiary);margin-bottom:14px;">
        各平台的重置周期起算时间相互独立（已自动应用各平台自定义起算时间）；点击平台可进入单平台 12 时段悬停交互图。
      </div>
      <div style="display:flex;flex-direction:column;gap:14px;">
        ${providers.map(p => {
          const u = p.usage || {};
          const w = Math.max(3, ((u.usd || 0) / maxUSD) * 100);
          const startLabel = u.periodStart
            ? `自 ${fmtShortDate(u.periodStart)} ${u.isCustomStart ? '起算（自定义）' : '重置至今'}`
            : '当前周期暂无重置时间戳';
          const buckets = u.buckets || [];
          const bPeak = Math.max(...buckets.map(b => b.usd), 0.0001);
          return `
            <div class="card clickable" style="padding:14px 16px;border-radius:14px;" data-open-provider="${p.id}">
              <div style="display:flex;align-items:center;justify-content:space-between;gap:10px;margin-bottom:8px;">
                <div style="display:flex;align-items:center;gap:8px;">
                  <span class="seg-dot" style="background:${p.accent}"></span>
                  <strong style="font-size:13.5px;">${esc(p.title)}</strong>
                  <span class="pill mono">${esc(startLabel)}</span>
                </div>
                <div class="mono" style="font-size:15px;font-weight:750;">${fmtUSD(u.usd || 0)} <span style="font-size:11.5px;font-weight:500;color:var(--text-tertiary)">· ${fmtTokens(u.totalTokens || 0)}</span></div>
              </div>
              <div class="model-bar-track" style="height:8px;margin-bottom:10px;">
                <div class="model-bar-fill" style="width:${w.toFixed(1)}%;background:linear-gradient(90deg,${p.accent},${p.accentSecondary})"></div>
              </div>
              <div style="display:flex;align-items:flex-end;gap:4px;height:36px;">
                ${buckets.map(b => {
                  const h = b.usd > 0 ? Math.max(5, Math.round((b.usd / bPeak) * 34)) : 3;
                  return `<div style="flex:1;height:${h}px;border-radius:3px;background:${b.usd > 0 ? `linear-gradient(180deg,${p.accentSecondary},${p.accent})` : 'var(--bar-empty)'}" title="${esc(b.rangeLabel)} · ${fmtUSD(b.usd)} · ${fmtTokens(b.tokens)}"></div>`;
                }).join('')}
              </div>
            </div>`;
        }).join('')}
      </div>`;
  }

  function bindOverviewEvents(data) {
    document.querySelectorAll('[data-open-provider]').forEach(el => {
      el.onclick = () => {
        state.tab = el.dataset.openProvider;
        state.hoveredBucket = null;
        updateURL();
        renderAll();
      };
    });
    const kpiH = document.getElementById('kpiHarnessesCard');
    if (kpiH) kpiH.onclick = () => { state.tab = 'harnesses'; updateURL(); renderAll(); };
    const goH = document.getElementById('goHarnessesBtn');
    if (goH) goH.onclick = () => { state.tab = 'harnesses'; updateURL(); renderAll(); };
    const quickCursor = document.getElementById('quickPresetCursorBtn');
    if (quickCursor) {
      quickCursor.onclick = () => {
        state.form = { ...HARNESS_PRESETS[0], tokens: '', requests: '' };
        state.editingHarnessId = null;
        state.tab = 'harnesses';
        updateURL();
        renderAll();
      };
    }

    // Bind overview stacked chart hover scrubbing
    const chart = document.getElementById('ovBarChart');
    if (!chart) return;
    const providers = data.providers || [];
    const bucketCount = Math.max(...providers.map(p => (p.usage?.buckets || []).length), 0);
    const refBuckets = providers.find(p => (p.usage?.buckets || []).length === bucketCount)?.usage?.buckets || [];
    const buckets = [];
    for (let i = 0; i < bucketCount; i++) {
      const parts = providers.map(p => {
        const b = p.usage?.buckets?.[i];
        return { name: p.shortTitle, color: p.accent, usd: b?.usd || 0, tokens: b?.tokens || 0, requests: b?.requests || 0 };
      });
      buckets.push({
        label: refBuckets[i]?.label || '',
        rangeLabel: refBuckets[i]?.rangeLabel || '',
        usd: parts.reduce((s, x) => s + x.usd, 0),
        tokens: parts.reduce((s, x) => s + x.tokens, 0),
        requests: parts.reduce((s, x) => s + x.requests, 0),
        parts,
      });
    }
    const rangeLabel = (RANGES.find(r => r.id === state.range) || RANGES[0]).label;
    const totalUSD = providers.reduce((s, p) => s + (p.usage?.usd || 0), 0);
    const totalTokens = providers.reduce((s, p) => s + (p.usage?.totalTokens || 0), 0);
    const totalReqs = providers.reduce((s, p) => s + (p.usage?.requests || 0), 0);
    const useTokens = buckets.every(b => b.usd <= 0) && totalTokens > 0;

    const heroVal = document.getElementById('ovHeroVal');
    const heroSub = document.getElementById('ovHeroSub');
    const heroStats = document.getElementById('ovHeroStats');
    const axisMid = document.getElementById('ovAxisMid');

    const resetHover = () => {
      chart.classList.remove('has-hover');
      chart.querySelectorAll('.bar-col').forEach(c => c.classList.remove('hovered'));
      heroVal.textContent = useTokens ? fmtTokens(totalTokens) : fmtUSD(totalUSD);
      heroVal.style.color = '';
      heroSub.textContent = `${rangeLabel} · 悬停任意柱子查看各平台分时段明细`;
      heroStats.innerHTML = `<div>Token <strong>${fmtTokens(totalTokens)}</strong></div><div>请求 <strong>${fmtInt(totalReqs)} 次</strong></div>`;
      axisMid.textContent = '悬停柱子查看分时段金额与平台占比';
    };

    chart.querySelectorAll('.bar-col').forEach(col => {
      col.onmouseenter = () => {
        const idx = Number(col.dataset.bidx);
        const b = buckets[idx];
        if (!b) return;
        chart.classList.add('has-hover');
        chart.querySelectorAll('.bar-col').forEach(c => c.classList.toggle('hovered', c === col));
        heroVal.textContent = useTokens ? fmtTokens(b.tokens) : fmtUSD(b.usd);
        heroVal.style.color = 'var(--accent)';
        heroSub.textContent = b.rangeLabel;
        heroStats.innerHTML = `<div>Token <strong>${fmtTokens(b.tokens)}</strong></div><div>请求 <strong>${fmtInt(b.requests)} 次</strong></div>`;
        const breakdown = b.parts.filter(pt => pt.usd > 0).map(pt => `${pt.name} ${fmtUSD(pt.usd)}`).join(' · ');
        axisMid.textContent = `${b.rangeLabel}${breakdown ? ' ｜ ' + breakdown : ''}`;
      };
    });
    chart.onmouseleave = resetHover;
  }

  // MARK: - Single Provider Deep Dive (Codex / Claude / AGY)

  function renderProviderDetailView(p, data) {
    const u = p.usage || {};
    const buckets = u.buckets || [];
    const models = u.models || [];
    const routed = u.routedUsage && u.routedUsage.requests > 0 ? u.routedUsage : null;
    const rangeLabel = (RANGES.find(r => r.id === state.range) || RANGES[0]).label;
    const useTokens = u.pricedTokens === 0 && u.totalTokens > 0;
    const peak = Math.max(...buckets.map(b => useTokens ? b.tokens : b.usd), 0.0001);
    const maxModelUSD = Math.max(...models.map(m => m.usd), 0.0001);

    const totalTok = Math.max(1, (u.inputTokens || 0) + (u.cachedTokens || 0) + (u.outputTokens || 0));
    const inPct = Math.round(((u.inputTokens || 0) / totalTok) * 100);
    const cachePct = Math.round(((u.cachedTokens || 0) / totalTok) * 100);
    const outPct = Math.max(0, 100 - inPct - cachePct);

    const subtitle = state.range === 'currentCycle' && u.periodStart
      ? (u.isCustomStart ? `自 ${fmtShortDate(u.periodStart)} 起算（本周期自定义）` : `自 ${fmtShortDate(u.periodStart)} 重置至今`)
      : state.range === 'all' && u.periodStart
        ? `自 ${fmtShortDate(u.periodStart)} 首次记录起`
        : (u.unpricedTokens > 0 ? 'USD 估算（含未标价 Token）' : '本地日志实时估算成本');

    return `
      <!-- Provider Top Banner -->
      <section class="card" style="padding:14px 20px;">
        <div style="display:flex;align-items:center;justify-content:space-between;gap:12px;flex-wrap:wrap;">
          <div style="display:flex;align-items:center;gap:12px;">
            <span class="provider-orb" style="width:12px;height:12px;background:${p.accent};box-shadow:0 0 14px ${p.accent}"></span>
            <div>
              <div style="font-size:18px;font-weight:750;display:flex;align-items:center;gap:8px;">
                <span>${esc(p.title)}</span>
                ${p.plan ? `<span class="pill">${esc(p.plan)}</span>` : ''}
                ${u.isCustomStart && state.range === 'currentCycle' ? `<span class="pill" style="color:${p.accent};border-color:${p.accent}55">自定义周期起算</span>` : ''}
              </div>
              <div style="font-size:12px;color:var(--text-tertiary);margin-top:2px;">${esc(p.subtitle)} · ${esc(subtitle)}</div>
            </div>
          </div>
          <div style="display:flex;gap:8px;align-items:center;">
            ${p.id === 'codex' && data.legacyCodexAvailable ? `<button class="icon-btn" id="openLegacyCodexBtn">打开旧版 Codex 原始看板 ↗</button>` : ''}
            <button class="icon-btn" id="backOverviewBtn">← 返回总览</button>
          </div>
        </div>
        ${(p.accounts || []).length > 0 ? `
          <div style="margin-top:12px;padding-top:10px;border-top:1px solid var(--border);display:flex;align-items:center;justify-content:space-between;gap:10px;flex-wrap:wrap;">
            <div style="display:flex;align-items:center;gap:6px;flex-wrap:wrap;">
              <span style="font-size:11px;color:var(--text-tertiary);font-weight:600;">账号</span>
              ${p.accounts.map(a => {
                const sel = a.id === p.viewingAccountId;
                return `<button class="icon-btn" data-select-account="${esc(a.id)}" title="${esc(a.fullLabel)}" style="height:28px;padding:0 10px;font-size:11.5px;gap:6px;${sel ? `border-color:${p.accent};color:${p.accent};background:${p.accent}1a;` : ''}">
                  <span style="width:6px;height:6px;border-radius:50%;background:${a.isActive ? '#22c55e' : 'var(--text-tertiary)'};display:inline-block;"></span>
                  <span>${esc(a.shortLabel)}</span>
                  ${a.surfaceBadge ? `<span style="font-size:10px;opacity:0.85;">[${esc(a.surfaceBadge)}]</span>` : ''}
                  ${p.accounts.length > 1 && a.headlinePercent != null ? `<strong class="mono">${a.isEstimated ? '~' : ''}${fmtPct(a.headlinePercent)}</strong>` : ''}
                </button>`;
              }).join('')}
            </div>
            ${p.accounts.length > 1 ? (state.range === 'currentCycle'
              ? `<span class="pill" style="font-size:11px;color:${p.accent};border-color:${p.accent}55;">当前周期严格按单号统计</span>`
              : `<div style="display:flex;gap:4px;align-items:center;">
                  <button class="icon-btn" data-cost-scope="currentAccount" style="height:26px;padding:0 9px;font-size:11px;${state.costScope === 'currentAccount' ? `border-color:${p.accent};color:${p.accent};background:${p.accent}1a;` : ''}">当前号消费</button>
                  <button class="icon-btn" data-cost-scope="allAccounts" style="height:26px;padding:0 9px;font-size:11px;${state.costScope === 'allAccounts' ? `border-color:${p.accent};color:${p.accent};background:${p.accent}1a;` : ''}">全部账号汇总</button>
                </div>`) : ''}
          </div>` : ''}
        ${p.error ? `<div style="margin-top:10px;font-size:12px;color:#fb923c;">状态提示：${esc(p.error)}</div>` : ''}
      </section>

      <!-- Quota Rings Section -->
      ${p.id === 'agy' && (p.groups || []).length > 1 ? `
        <section class="equal-two">
          ${p.groups.map(g => `
            <div class="card">
              <div class="section-head">
                <div class="section-title">${esc(g.name)}</div>
                <span class="pill">AGY 模型组</span>
              </div>
              <div class="rings-row">
                <div class="ring-box">
                  ${renderRingSVG(g.fiveHourRemaining, p.accent, p.accentSecondary, 68, 6.5)}
                  <div class="ring-info">
                    <div class="ring-title">5 小时窗口</div>
                    <div class="ring-reset mono">${fmtCountdown(g.fiveHourResetsAt)}</div>
                    <div class="ring-budget mono">已用 ${fmtUSD(p.fiveHour?.cycleUsedUSD || 0)}</div>
                  </div>
                </div>
                <div class="ring-box">
                  ${renderRingSVG(g.weeklyRemaining, p.accent, p.accentSecondary, 68, 6.5)}
                  <div class="ring-info">
                    <div class="ring-title">每周周期</div>
                    <div class="ring-reset mono">${fmtCountdown(g.weeklyResetsAt)}</div>
                    <div class="ring-budget mono">已用 ${fmtUSD(p.weekly?.cycleUsedUSD || 0)}${p.weekly?.cycleMaxUSD ? ` / ${p.weekly.isMaxEstimated ? '约 ' : ''}${fmtUSD(p.weekly.cycleMaxUSD)}` : ''}</div>
                  </div>
                </div>
              </div>
            </div>`).join('')}
        </section>` : `
        <section class="equal-two">
          ${renderLargeQuotaCard('5 小时额度窗口', p.fiveHour, p.accent, p.accentSecondary)}
          ${renderLargeQuotaCard('每周额度周期', p.weekly, p.accent, p.accentSecondary)}
        </section>`}

      ${(p.extraWindows || []).length > 0 ? `
        <section class="card" style="padding:13px 18px;">
          <div style="display:flex;align-items:center;gap:14px;flex-wrap:wrap;">
            <span style="font-size:12px;font-weight:700;color:var(--text-secondary);">子模型独立额度</span>
            ${p.extraWindows.map(w => `
              <span class="pill mono" style="font-size:11.5px;padding:4px 10px;">
                ${esc(w.label)} · 剩余 <strong style="color:var(--text-primary)">${fmtPct(w.remaining)}</strong> (${fmtCountdown(w.resetsAt)})
              </span>`).join('')}
          </div>
        </section>` : ''}

      <!-- Hover-Scrubbing Interactive Usage Chart + Token Composition -->
      <section class="two-col">
        <div class="card">
          <div class="section-head">
            <div class="section-title">${esc(p.shortTitle)} · ${rangeLabel}用量估算${p.id === 'agy' ? '（自有模型）' : ''}</div>
            <span class="section-sub mono">悬停柱子实时查看分时段金额</span>
          </div>

          <div class="chart-hero">
            <div>
              <div class="hero-usd mono" id="pHeroVal">${useTokens ? fmtTokens(u.totalTokens || 0) : fmtUSD(u.usd || 0)}</div>
              <div class="hero-sub mono" id="pHeroSub">${esc(subtitle)}</div>
            </div>
            <div class="hero-stats mono" id="pHeroStats">
              <div>Token <strong>${fmtTokens(u.totalTokens || 0)}</strong></div>
              <div>${fmtInt(u.requests || 0)} 次${u.cacheHitRate != null ? ` · 缓存 ${Math.round(u.cacheHitRate * 100)}%` : ''}</div>
            </div>
          </div>

          <div class="bar-chart" id="pBarChart">
            ${buckets.map((b, i) => {
              const val = useTokens ? b.tokens : b.usd;
              const h = val > 0 ? Math.max(10, Math.round((val / peak) * 156)) : 0;
              return `
                <div class="bar-col" data-bidx="${i}">
                  ${val > 0
                    ? `<div class="bar-stack"><div class="bar-fill" style="height:${h}px;background:linear-gradient(180deg,${p.accentSecondary},${p.accent})"></div></div>`
                    : `<div class="bar-empty"></div>`}
                </div>`;
            }).join('')}
          </div>

          <div class="chart-axis mono">
            <span>${esc(buckets[0]?.label || '')}</span>
            <span id="pAxisMid" style="color:var(--text-secondary)">${buckets.length > 0 ? '悬停任意柱子查看明细' : '暂无记录'}</span>
            <span>${esc(buckets[buckets.length - 1]?.label || '')}</span>
          </div>
        </div>

        <div class="card">
          <div class="section-head">
            <div class="section-title">Token 结构与缓存效率</div>
            ${u.cacheHitRate != null ? `<span class="pill mono" style="color:${p.accent}">缓存命中 ${Math.round(u.cacheHitRate * 100)}%</span>` : ''}
          </div>
          <div class="ratio-bar" style="height:10px;margin-top:4px;">
            <div class="ratio-seg" style="width:${inPct}%;background:${p.accent}" title="未缓存输入"></div>
            <div class="ratio-seg" style="width:${cachePct}%;background:${p.accentSecondary}" title="缓存命中"></div>
            <div class="ratio-seg" style="width:${outPct}%;background:#94a3b8" title="输出"></div>
          </div>
          <div class="comp-grid">
            <div class="comp-tile">
              <div class="k"><span class="seg-dot" style="background:${p.accent}"></span>未缓存输入</div>
              <div class="v mono">${fmtTokens(u.inputTokens || 0)}</div>
              <div class="p mono">${inPct}%</div>
            </div>
            <div class="comp-tile">
              <div class="k"><span class="seg-dot" style="background:${p.accentSecondary}"></span>缓存命中</div>
              <div class="v mono">${fmtTokens(u.cachedTokens || 0)}</div>
              <div class="p mono">${cachePct}%</div>
            </div>
            <div class="comp-tile">
              <div class="k"><span class="seg-dot" style="background:#94a3b8"></span>模型输出</div>
              <div class="v mono">${fmtTokens(u.outputTokens || 0)}</div>
              <div class="p mono">${outPct}%</div>
            </div>
          </div>

          ${u.performance && (u.performance.ttftMedianMs != null || u.performance.tps != null) ? `
            <div style="margin-top:14px;padding-top:12px;border-top:1px solid var(--border);">
              <div style="display:flex;align-items:center;justify-content:space-between;margin-bottom:8px;">
                <span style="font-size:11.5px;font-weight:700;color:var(--text-secondary);">响应性能 · 首字时间 & TPS</span>
                <span class="pill" style="font-size:10px;">${u.performance.isEstimated ? '会话日志估算（≈）' : '原生库精确计时'}</span>
              </div>
              <div style="display:grid;grid-template-columns:1fr 1fr;gap:10px;">
                <div class="comp-tile">
                  <div class="k">首字时间（TTFT 中位数）</div>
                  <div class="v mono" style="color:${p.accent}">${fmtTTFT(u.performance.ttftMedianMs, u.performance.isEstimated)}</div>
                  <div class="p mono">${u.performance.ttftSamples > 0 ? (u.performance.ttftP95Ms != null && u.performance.ttftSamples >= 5 ? `P95 ${fmtTTFT(u.performance.ttftP95Ms, u.performance.isEstimated)} · ${fmtInt(u.performance.ttftSamples)} 样本` : `${fmtInt(u.performance.ttftSamples)} 样本`) : '暂无首字样本'}</div>
                </div>
                <div class="comp-tile">
                  <div class="k">生成速度（加权 TPS）</div>
                  <div class="v mono" style="color:${p.accentSecondary}">${fmtTPS(u.performance.tps, u.performance.isEstimated, false)}</div>
                  <div class="p mono">${u.performance.speedSamples > 0 ? `${fmtInt(u.performance.speedSamples)} 次有效请求` : '输出未达统计门槛'}</div>
                </div>
              </div>
            </div>` : ''}

          <div style="margin-top:14px;padding-top:12px;border-top:1px solid var(--border);display:flex;justify-content:space-between;font-size:12px;color:var(--text-secondary);" class="mono">
            <span>已标价 Token：<strong>${fmtTokens(u.pricedTokens || 0)}</strong></span>
            <span>未标价：<strong>${fmtTokens(u.unpricedTokens || 0)}</strong></span>
          </div>
        </div>
      </section>

      <!-- Full Model Breakdown -->
      <section class="card">
        <div class="section-head">
          <div class="section-title">${esc(p.shortTitle)} · ${p.id === 'agy' ? '自有模型明细分布' : '模型明细分布'}</div>
          <span class="section-sub mono">共 ${models.length} 个模型</span>
        </div>
        ${models.length === 0
          ? `<div class="empty-state">${rangeLabel}暂无${p.id === 'agy' ? '自有模型' : '模型'}消费明细</div>`
          : `<div class="model-list">
              ${models.map(m => {
                const share = (u.usd || 0) > 0 ? Math.round((m.usd / u.usd) * 100) : 0;
                const barW = Math.max(4, (m.usd / maxModelUSD) * 100);
                const spdTag = fmtModelSpeedTag(m);
                return `
                  <div class="model-row">
                    <div class="model-name-wrap">
                      <span class="seg-dot" style="background:${p.accent}"></span>
                      <span class="model-name" title="${esc(m.name)}">${esc(m.name)}</span>
                    </div>
                    <div class="model-bar-track"><div class="model-bar-fill" style="width:${barW.toFixed(1)}%;background:linear-gradient(90deg,${p.accent},${p.accentSecondary})"></div></div>
                    <div class="model-usd mono">${fmtUSD(m.usd)}</div>
                    <div class="model-tok mono">${fmtTokens(m.tokens)} · ${share}%${spdTag ? ` <span style="color:var(--text-tertiary);">· ${esc(spdTag)}</span>` : ''}</div>
                  </div>`;
              }).join('')}
            </div>`}
      </section>

      ${((p.routedGroups || []).length > 0 || routed) ? renderRoutedUsageSection(p.routedGroups || [], routed, rangeLabel) : ''}

      ${renderFooterHTML(data)}
    `;
  }

  function renderRoutedUsageSection(routedGroups, r, rangeLabel) {
    const rAccent = '#E6804D';
    const rAccent2 = '#F59E0B';
    const hasGroups = routedGroups.length > 0;
    const titleLabel = r
      ? (hasGroups ? `Claude / GPT · ${esc(r.label)} 单独额度与用量` : `${esc(r.label)} · ${rangeLabel}单独统计`)
      : 'Claude / GPT · 单独额度';

    const groupsHTML = hasGroups ? `
      <div style="display:grid;grid-template-columns:repeat(auto-fit,minmax(260px,1fr));gap:14px;margin-top:8px;">
        ${routedGroups.map(g => {
          const shortName = g.name === 'Claude and GPT models' ? 'Claude / GPT' : g.name;
          const fiveSpend = g.fiveHourUsedUSD != null
            ? (g.fiveHourMaxUSD != null ? `${fmtUSD(g.fiveHourUsedUSD)} / ~${fmtUSD(g.fiveHourMaxUSD)}` : `已用 ${fmtUSD(g.fiveHourUsedUSD)}`)
            : '';
          const weekSpend = g.weeklyUsedUSD != null
            ? (g.weeklyMaxUSD != null ? `${fmtUSD(g.weeklyUsedUSD)} / ~${fmtUSD(g.weeklyMaxUSD)}` : `已用 ${fmtUSD(g.weeklyUsedUSD)}`)
            : '';
          return `
            <div style="padding:12px 14px;border-radius:14px;background:rgba(255,255,255,0.025);border:1px solid var(--border);">
              <div style="display:flex;align-items:center;justify-content:space-between;margin-bottom:10px;">
                <strong style="font-size:13px;">${esc(shortName)}</strong>
                <span class="pill mono" style="font-size:10.5px;">独立模型池</span>
              </div>
              <div class="rings-row">
                <div class="ring-box">
                  ${renderRingSVG(g.fiveHourRemaining, g.fiveHourDisabled ? '#64748b' : rAccent, g.fiveHourDisabled ? '#94a3b8' : rAccent2, 62, 6)}
                  <div class="ring-info">
                    <div class="ring-title">5 小时窗口</div>
                    <div class="ring-reset mono">${g.fiveHourDisabled ? '周额耗尽' : fmtCountdown(g.fiveHourResetsAt)}</div>
                    ${fiveSpend ? `<div class="ring-budget mono">${esc(fiveSpend)}</div>` : ''}
                  </div>
                </div>
                <div class="ring-box">
                  ${renderRingSVG(g.weeklyRemaining, g.weeklyDisabled ? '#64748b' : rAccent, g.weeklyDisabled ? '#94a3b8' : rAccent2, 62, 6)}
                  <div class="ring-info">
                    <div class="ring-title">每周周期</div>
                    <div class="ring-reset mono">${g.weeklyDisabled ? '已暂停' : fmtCountdown(g.weeklyResetsAt)}</div>
                    ${weekSpend ? `<div class="ring-budget mono">${esc(weekSpend)}</div>` : ''}
                  </div>
                </div>
              </div>
            </div>`;
        }).join('')}
      </div>` : '';

    let usageHTML = '';
    if (r) {
      const rBuckets = r.buckets || [];
      const rModels = r.models || [];
      const rUseTokens = r.pricedTokens === 0 && r.totalTokens > 0;
      const rPeak = Math.max(...rBuckets.map(b => rUseTokens ? b.tokens : b.usd), 0.0001);
      const rMaxModelUSD = Math.max(...rModels.map(m => m.usd), 0.0001);
      usageHTML = `
        <div class="two-col" style="${hasGroups ? 'margin-top:16px;padding-top:14px;border-top:1px solid var(--border);' : 'margin-top:8px;'}">
          <div>
            <div class="chart-hero">
              <div>
                <div class="hero-usd mono" id="pRoutedHeroVal">${rUseTokens ? fmtTokens(r.totalTokens || 0) : fmtUSD(r.usd || 0)}</div>
                <div class="hero-sub mono" id="pRoutedHeroSub">${esc(r.label)} · ${rangeLabel}独立成本估算</div>
              </div>
              <div class="hero-stats mono" id="pRoutedHeroStats">
                <div>Token <strong>${fmtTokens(r.totalTokens || 0)}</strong></div>
                <div>${fmtInt(r.requests || 0)} 次${r.cacheHitRate != null ? ` · 缓存 ${Math.round(r.cacheHitRate * 100)}%` : ''}${r.performance && (r.performance.ttftMedianMs != null || r.performance.tps != null) ? `${r.performance.ttftMedianMs != null ? ` · 首字 ${fmtTTFT(r.performance.ttftMedianMs, r.performance.isEstimated)}` : ''}${r.performance.tps != null ? ` · ${fmtTPS(r.performance.tps, r.performance.isEstimated, true)}` : ''}` : ''}</div>
              </div>
            </div>

            <div class="bar-chart" id="pRoutedBarChart" style="height:120px;">
              ${rBuckets.map((b, i) => {
                const val = rUseTokens ? b.tokens : b.usd;
                const h = val > 0 ? Math.max(8, Math.round((val / rPeak) * 108)) : 0;
                return `
                  <div class="bar-col" data-bidx="${i}">
                    ${val > 0
                      ? `<div class="bar-stack"><div class="bar-fill" style="height:${h}px;background:linear-gradient(180deg,${rAccent2},${rAccent})"></div></div>`
                      : `<div class="bar-empty"></div>`}
                  </div>`;
              }).join('')}
            </div>

            <div class="chart-axis mono">
              <span>${esc(rBuckets[0]?.label || '')}</span>
              <span id="pRoutedAxisMid" style="color:var(--text-secondary)">${rBuckets.length > 0 ? '悬停柱子查看分时段用量' : '暂无记录'}</span>
              <span>${esc(rBuckets[rBuckets.length - 1]?.label || '')}</span>
            </div>
          </div>

          <div style="display:flex;flex-direction:column;justify-content:space-between;gap:12px;">
            <div>
              <div style="font-size:12px;font-weight:700;color:var(--text-secondary);margin-bottom:10px;">单独模型明细（共 ${rModels.length} 个）</div>
              <div class="model-list">
                ${rModels.map(m => {
                  const share = (r.usd || 0) > 0 ? Math.round((m.usd / r.usd) * 100) : 0;
                  const barW = Math.max(4, (m.usd / rMaxModelUSD) * 100);
                  const spdTag = fmtModelSpeedTag(m);
                  return `
                    <div class="model-row">
                      <div class="model-name-wrap">
                        <span class="seg-dot" style="background:${rAccent}"></span>
                        <span class="model-name" title="${esc(m.name)}">${esc(m.name)}</span>
                      </div>
                      <div class="model-bar-track"><div class="model-bar-fill" style="width:${barW.toFixed(1)}%;background:linear-gradient(90deg,${rAccent},${rAccent2})"></div></div>
                      <div class="model-usd mono">${fmtUSD(m.usd)}</div>
                      <div class="model-tok mono">${fmtTokens(m.tokens)} · ${share}%${spdTag ? ` <span style="color:var(--text-tertiary);">· ${esc(spdTag)}</span>` : ''}</div>
                    </div>`;
                }).join('')}
              </div>
            </div>

            <div style="padding-top:10px;border-top:1px solid var(--border);display:flex;justify-content:space-between;gap:8px;flex-wrap:wrap;font-size:11.5px;color:var(--text-secondary);" class="mono">
              <span>输入 ${fmtTokens(r.inputTokens || 0)}</span>
              <span>缓存 ${fmtTokens(r.cachedTokens || 0)}</span>
              <span>输出 ${fmtTokens(r.outputTokens || 0)}</span>
            </div>
          </div>
        </div>`;
    }

    return `
      <!-- Separate Routed Third-Party Model Quota & Usage (e.g. Claude / GPT / Opus inside AGY) -->
      <section class="card" style="border-color:rgba(230,128,77,0.32);">
        <div class="section-head">
          <div class="section-title">
            <span class="provider-orb" style="background:${rAccent};box-shadow:0 0 10px ${rAccent}88"></span>
            <span>${titleLabel}</span>
            <span class="pill" style="color:${rAccent};border-color:rgba(230,128,77,0.38);">单独计算 · 不计入状态栏与主用量</span>
          </div>
          <span class="section-sub mono">AGY 内第三方模型独立统计</span>
        </div>
        ${groupsHTML}
        ${usageHTML}
      </section>`;
  }

  function renderLargeQuotaCard(title, win, a, b) {
    const startText = win?.cycleStart
      ? (win.isCustomStart ? `起算 ${fmtShortDate(win.cycleStart)}（自定义）` : `起算 ${fmtShortDate(win.cycleStart)}`)
      : '等待同步';
    const pillText = win?.isEstimated
      ? (win.projectionBadge || '推算已重置')
      : fmtCountdown(win?.resetsAt);
    const pillStyle = win?.isEstimated
      ? 'border-color:rgba(52,211,153,0.45);color:#34d399;background:rgba(52,211,153,0.12);'
      : '';
    return `
      <div class="card" title="${esc(win?.projectionDetail || '')}">
        <div style="display:flex;align-items:center;gap:18px;">
          ${renderRingSVG(win?.remaining, a, b, 78, 7)}
          <div style="flex:1;min-width:0;">
            <div style="display:flex;align-items:center;justify-content:space-between;gap:8px;">
              <div style="font-size:15px;font-weight:700;">${esc(title)}</div>
              <span class="pill mono" style="${pillStyle}">${esc(pillText)}</span>
            </div>
            ${win?.projectionNote ? `<div style="font-size:11.5px;color:#34d399;margin-top:6px;">${esc(win.projectionNote)}</div>` : ''}
            <div class="mono" style="font-size:12.5px;color:var(--text-secondary);margin-top:8px;">
              周期已用 <strong style="color:var(--text-primary)">${fmtUSD(win?.cycleUsedUSD || 0)}</strong>
              ${win?.cycleMaxUSD ? ` / ${win.isMaxEstimated ? '推算上限 ' : '预算上限 '}<strong style="color:var(--text-primary)">${fmtUSD(win.cycleMaxUSD)}</strong>` : ''}
            </div>
            <div class="mono" style="font-size:11px;color:var(--text-tertiary);margin-top:4px;">${esc(startText)}</div>
          </div>
        </div>
      </div>`;
  }

  function bindProviderDetailEvents(p) {
    const back = document.getElementById('backOverviewBtn');
    if (back) back.onclick = () => { state.tab = 'overview'; updateURL(); renderAll(); };
    const legacy = document.getElementById('openLegacyCodexBtn');
    if (legacy) {
      legacy.onclick = async () => {
        showToast('正在打开旧版 Codex 原始看板…');
        const r = await fetch('/api/open-legacy-codex', { method: 'POST' });
        if (!r.ok) showToast('旧版 codex-usage 服务未运行');
      };
    }

    document.querySelectorAll('[data-select-account]').forEach(btn => {
      btn.onclick = () => {
        const aid = btn.dataset.selectAccount || '';
        if (state.selectedAccounts[p.id] === aid && p.viewingAccountId === aid) return;
        state.selectedAccounts[p.id] = aid;
        fetchOverview(false);
      };
    });
    document.querySelectorAll('[data-cost-scope]').forEach(btn => {
      btn.onclick = () => {
        const nextScope = btn.dataset.costScope || 'currentAccount';
        if (state.costScope === nextScope) return;
        state.costScope = nextScope;
        fetchOverview(false);
      };
    });

    const u = p.usage || {};
    const chart = document.getElementById('pBarChart');
    if (chart) {
      const buckets = u.buckets || [];
      const useTokens = u.pricedTokens === 0 && u.totalTokens > 0;
      const heroVal = document.getElementById('pHeroVal');
      const heroSub = document.getElementById('pHeroSub');
      const heroStats = document.getElementById('pHeroStats');
      const axisMid = document.getElementById('pAxisMid');
      const defaultSub = heroSub.textContent;
      const defaultStats = heroStats.innerHTML;

      chart.querySelectorAll('.bar-col').forEach(col => {
        col.onmouseenter = () => {
          const b = buckets[Number(col.dataset.bidx)];
          if (!b) return;
          chart.classList.add('has-hover');
          chart.querySelectorAll('.bar-col').forEach(c => c.classList.toggle('hovered', c === col));
          heroVal.textContent = useTokens ? fmtTokens(b.tokens) : fmtUSD(b.usd);
          heroVal.style.color = p.accent;
          heroSub.textContent = b.rangeLabel;
          heroStats.innerHTML = `<div>Token <strong>${fmtTokens(b.tokens)}</strong></div><div><strong>${fmtInt(b.requests)} 次请求</strong></div>`;
          axisMid.textContent = `${b.rangeLabel} ｜ ${fmtUSD(b.usd)} · ${fmtTokens(b.tokens)}`;
        };
      });
      chart.onmouseleave = () => {
        chart.classList.remove('has-hover');
        chart.querySelectorAll('.bar-col').forEach(c => c.classList.remove('hovered'));
        heroVal.textContent = useTokens ? fmtTokens(u.totalTokens || 0) : fmtUSD(u.usd || 0);
        heroVal.style.color = '';
        heroSub.textContent = defaultSub;
        heroStats.innerHTML = defaultStats;
        axisMid.textContent = buckets.length > 0 ? '悬停任意柱子查看明细' : '暂无记录';
      };
    }

    const rChart = document.getElementById('pRoutedBarChart');
    const r = u.routedUsage;
    if (rChart && r) {
      const rBuckets = r.buckets || [];
      const rUseTokens = r.pricedTokens === 0 && r.totalTokens > 0;
      const rVal = document.getElementById('pRoutedHeroVal');
      const rSub = document.getElementById('pRoutedHeroSub');
      const rStats = document.getElementById('pRoutedHeroStats');
      const rAxisMid = document.getElementById('pRoutedAxisMid');
      const rDefaultSub = rSub.textContent;
      const rDefaultStats = rStats.innerHTML;

      rChart.querySelectorAll('.bar-col').forEach(col => {
        col.onmouseenter = () => {
          const b = rBuckets[Number(col.dataset.bidx)];
          if (!b) return;
          rChart.classList.add('has-hover');
          rChart.querySelectorAll('.bar-col').forEach(c => c.classList.toggle('hovered', c === col));
          rVal.textContent = rUseTokens ? fmtTokens(b.tokens) : fmtUSD(b.usd);
          rVal.style.color = '#E6804D';
          rSub.textContent = b.rangeLabel;
          rStats.innerHTML = `<div>Token <strong>${fmtTokens(b.tokens)}</strong></div><div><strong>${fmtInt(b.requests)} 次请求</strong></div>`;
          rAxisMid.textContent = `${b.rangeLabel} ｜ ${fmtUSD(b.usd)} · ${fmtTokens(b.tokens)}`;
        };
      });
      rChart.onmouseleave = () => {
        rChart.classList.remove('has-hover');
        rChart.querySelectorAll('.bar-col').forEach(c => c.classList.remove('hovered'));
        rVal.textContent = rUseTokens ? fmtTokens(r.totalTokens || 0) : fmtUSD(r.usd || 0);
        rVal.style.color = '';
        rSub.textContent = rDefaultSub;
        rStats.innerHTML = rDefaultStats;
        rAxisMid.textContent = rBuckets.length > 0 ? '悬停柱子查看分时段用量' : '暂无记录';
      };
    }
  }

  // MARK: - External AI / Harness Hub

  function renderHarnessesView(data) {
    const harnesses = data.harnesses || [];
    const f = state.form;
    const apiBase = location.origin;
    const curlExample = `curl -sS -X POST ${apiBase}/api/harnesses \\
  -H "Content-Type: application/json" \\
  -d '{
    "id": "cursor",
    "name": "Cursor",
    "shortName": "Cursor",
    "accentHex": "#38BDF8",
    "primaryLabel": "本月快问",
    "primaryRemainingPercent": 78,
    "spendUSD": 12.5,
    "budgetUSD": 20.0,
    "tokens": 18500000,
    "requests": 142
  }'`;

    const jsonExample = `{
  "id": "opencode",
  "name": "OpenCode",
  "shortName": "OC",
  "symbol": "terminal",
  "accentHex": "#22C55E",
  "primaryLabel": "周额度",
  "primaryRemainingPercent": 84,
  "spendUSD": 6.4,
  "budgetUSD": 30.0,
  "note": "写入 ~/.config/ai-quota-bar/harnesses/opencode.json 自动生效"
}`;

    return `
      <!-- Connected External AI Cards -->
      <section class="card">
        <div class="section-head">
          <div class="section-title">
            <span>已接入的外部 AI / Harness</span>
            <span class="pill mono">${harnesses.length} 个</span>
          </div>
          <div style="display:flex;gap:8px;">
            <button class="icon-btn" id="openHarnessesFolderBtn">在 Finder 中打开目录</button>
          </div>
        </div>
        ${harnesses.length === 0
          ? `<div class="empty-state">尚未接入外部 AI 模型。在下方选择预设模板（Cursor / OpenCode / Windsurf / Copilot / DeepSeek）即可一键添加，保存后自动同步至菜单栏与桌面 2×2 小窗。</div>`
          : `<div class="harness-grid">${harnesses.map(h => renderHarnessCardHTML(h, true)).join('')}</div>`}
      </section>

      <!-- Visual Connector Form + Automation Guide -->
      <section class="two-col">
        <div class="card">
          <div class="section-head">
            <div class="section-title">${state.editingHarnessId ? `编辑外部 AI：${esc(state.editingHarnessId)}` : '可视化接入新 AI / Harness'}</div>
            ${state.editingHarnessId ? `<button class="icon-btn" id="cancelEditBtn">取消编辑</button>` : `<span class="section-sub">写入 ~/.config/ai-quota-bar/harnesses/</span>`}
          </div>

          <div class="preset-row">
            ${HARNESS_PRESETS.map((pr, idx) => `
              <button class="preset-chip" data-preset="${idx}">
                <span class="seg-dot" style="background:${pr.accentHex}"></span>${esc(pr.name)}
              </button>`).join('')}
          </div>

          <form id="harnessForm" class="form-grid">
            <div class="field">
              <label>模型 ID（字母/数字/-/_）*</label>
              <input name="id" required pattern="[a-zA-Z0-9_-]{1,48}" value="${esc(f.id || '')}" placeholder="如 cursor / opencode / deepseek" />
            </div>
            <div class="field">
              <label>显示名称 *</label>
              <input name="name" required value="${esc(f.name || '')}" placeholder="如 Cursor / DeepSeek API" />
            </div>
            <div class="field">
              <label>短名称（桌面小窗圆环内显示）</label>
              <input name="shortName" value="${esc(f.shortName || '')}" placeholder="如 Cursor / DS" />
            </div>
            <div class="field">
              <label>主题色</label>
              <div class="swatch-row">
                ${SWATCHES.map(hex => `<button type="button" class="swatch ${safeHex(f.accentHex).toUpperCase() === hex ? 'active' : ''}" data-swatch="${hex}" style="background:${hex}"></button>`).join('')}
                <input name="accentHex" value="${esc(safeHex(f.accentHex))}" style="width:92px;font-family:monospace;" />
              </div>
            </div>
            <div class="field">
              <label>主额度名称</label>
              <input name="primaryLabel" value="${esc(f.primaryLabel || '额度')}" placeholder="如 本月快问 / 周额度" />
            </div>
            <div class="field">
              <label>主额度剩余百分比 (0–100)</label>
              <input name="primaryRemainingPercent" type="number" step="0.1" min="0" max="100" value="${f.primaryRemainingPercent ?? ''}" placeholder="如 78" />
            </div>
            <div class="field">
              <label>副额度名称（可选）</label>
              <input name="secondaryLabel" value="${esc(f.secondaryLabel || '')}" placeholder="如 慢速池 / 5h 窗口" />
            </div>
            <div class="field">
              <label>副额度剩余百分比（可选）</label>
              <input name="secondaryRemainingPercent" type="number" step="0.1" min="0" max="100" value="${f.secondaryRemainingPercent ?? ''}" placeholder="留空则不显示" />
            </div>
            <div class="field">
              <label>已用花费 USD（可选）</label>
              <input name="spendUSD" type="number" step="0.01" min="0" value="${f.spendUSD ?? ''}" placeholder="如 12.5" />
            </div>
            <div class="field">
              <label>预算上限 USD（可选）</label>
              <input name="budgetUSD" type="number" step="0.01" min="0" value="${f.budgetUSD ?? ''}" placeholder="如 20.0" />
            </div>
            <div class="field">
              <label>Token 数（可选）</label>
              <input name="tokens" type="number" step="1" min="0" value="${f.tokens ?? ''}" placeholder="如 18500000" />
            </div>
            <div class="field">
              <label>请求次数（可选）</label>
              <input name="requests" type="number" step="1" min="0" value="${f.requests ?? ''}" placeholder="如 142" />
            </div>
            <div class="field full">
              <label>备注说明（可选）</label>
              <input name="note" value="${esc(f.note || '')}" placeholder="如 套餐说明、同步脚本来源等" />
            </div>
            <div class="field full" style="flex-direction:row;justify-content:flex-end;gap:8px;margin-top:4px;">
              <button type="submit" class="icon-btn primary" style="height:36px;padding:0 18px;">保存并立即同步到 App</button>
            </div>
          </form>
        </div>

        <div class="card" style="display:flex;flex-direction:column;gap:14px;">
          <div class="section-head" style="margin-bottom:0;">
            <div class="section-title">脚本 / CLI / Agent 自动推送接入</div>
            <span class="pill">零编译热加载</span>
          </div>
          <div style="font-size:12.5px;color:var(--text-secondary);line-height:1.6;">
            任何外部脚本、CLI 工具或 AI Harness 都可以通过以下两种方式自动上报实时额度与费用，无需修改和重编译 App：
          </div>

          <div>
            <div style="display:flex;align-items:center;justify-content:space-between;margin-bottom:6px;">
              <strong style="font-size:12px;">方式 1：本地 HTTP API 一键推送</strong>
              <button class="icon-btn" style="height:26px;font-size:11px;" id="copyCurlBtn">复制命令</button>
            </div>
            <div class="code-box" id="curlCode">${esc(curlExample)}</div>
          </div>

          <div>
            <div style="display:flex;align-items:center;justify-content:space-between;margin-bottom:6px;">
              <strong style="font-size:12px;">方式 2：写入本地 JSON（${esc(data.harnessesDir)}/*.json）</strong>
              <button class="icon-btn" style="height:26px;font-size:11px;" id="copyJsonBtn">复制 JSON</button>
            </div>
            <div class="code-box" id="jsonCode">${esc(jsonExample)}</div>
          </div>
        </div>
      </section>

      ${renderFooterHTML(data)}
    `;
  }

  function renderHarnessCardHTML(h, showActions) {
    const color = safeHex(h.accentHex, '#38bdf8');
    const budgetPct = h.spendUSD != null && h.budgetUSD > 0 ? Math.min(100, Math.round((h.spendUSD / h.budgetUSD) * 100)) : null;
    return `
      <div class="card" style="padding:15px 16px;border-radius:16px;">
        <div style="display:flex;align-items:center;justify-content:space-between;gap:8px;margin-bottom:12px;">
          <div style="display:flex;align-items:center;gap:8px;min-width:0;">
            <span class="provider-orb" style="background:${color};box-shadow:0 0 10px ${color}88"></span>
            <div style="min-width:0;">
              <div style="font-size:14px;font-weight:700;white-space:nowrap;overflow:hidden;text-overflow:ellipsis;">${esc(h.name)}</div>
              <div class="mono" style="font-size:10.5px;color:var(--text-tertiary);">id: ${esc(h.id)} · ${fmtShortDate(h.updatedAt)}</div>
            </div>
          </div>
          ${showActions ? `
            <div style="display:flex;gap:5px;">
              <button class="icon-btn" style="height:26px;padding:0 8px;font-size:11px;" data-edit-harness="${esc(h.id)}">编辑</button>
              <button class="icon-btn danger" style="height:26px;padding:0 8px;font-size:11px;" data-del-harness="${esc(h.id)}">删除</button>
            </div>` : ''}
        </div>

        <div style="display:flex;align-items:center;gap:14px;">
          ${renderRingSVG(h.primaryRemainingPercent, color, color, 58, 5.5)}
          <div style="flex:1;min-width:0;display:flex;flex-direction:column;gap:4px;">
            <div style="font-size:12px;font-weight:650;">${esc(h.primaryLabel || '主额度')} <span class="mono" style="color:${color}">${fmtPct(h.primaryRemainingPercent)}</span></div>
            ${h.secondaryLabel && h.secondaryRemainingPercent != null ? `<div style="font-size:11.5px;color:var(--text-secondary);">${esc(h.secondaryLabel)}：<strong class="mono">${fmtPct(h.secondaryRemainingPercent)}</strong></div>` : ''}
            ${h.spendUSD != null ? `<div class="mono" style="font-size:11.5px;color:var(--text-secondary);">花费 <strong style="color:var(--text-primary)">${fmtUSD(h.spendUSD)}</strong>${h.budgetUSD ? ` / ${fmtUSD(h.budgetUSD)}` : ''}</div>` : ''}
            ${(h.tokens != null || h.requests != null) ? `<div class="mono" style="font-size:11px;color:var(--text-tertiary);">${h.tokens != null ? fmtTokens(h.tokens) + ' Token' : ''}${h.tokens != null && h.requests != null ? ' · ' : ''}${h.requests != null ? fmtInt(h.requests) + ' 次' : ''}</div>` : ''}
          </div>
        </div>

        ${budgetPct != null ? `<div class="ratio-bar" style="margin-top:10px;"><div class="ratio-seg" style="width:${budgetPct}%;background:${color}"></div></div>` : ''}
        ${h.note ? `<div style="margin-top:8px;font-size:11px;color:var(--text-tertiary);line-height:1.45;">${esc(h.note)}</div>` : ''}
      </div>`;
  }

  function bindHarnessEvents() {
    const openDir = document.getElementById('openHarnessesFolderBtn');
    if (openDir) openDir.onclick = async () => {
      await fetch('/api/open-harnesses-folder', { method: 'POST' });
      showToast('已在 Finder 中打开接入目录');
    };

    document.querySelectorAll('[data-preset]').forEach(btn => {
      btn.onclick = () => {
        const preset = HARNESS_PRESETS[Number(btn.dataset.preset)];
        state.editingHarnessId = null;
        state.form = { ...preset, tokens: '', requests: '' };
        renderAll();
      };
    });

    document.querySelectorAll('[data-swatch]').forEach(btn => {
      btn.onclick = () => {
        const hex = btn.dataset.swatch;
        state.form.accentHex = hex;
        const input = document.querySelector('#harnessForm input[name="accentHex"]');
        if (input) input.value = hex;
        document.querySelectorAll('[data-swatch]').forEach(s => s.classList.toggle('active', s === btn));
      };
    });

    document.querySelectorAll('[data-edit-harness]').forEach(btn => {
      btn.onclick = () => {
        const h = (state.data?.harnesses || []).find(x => x.id === btn.dataset.editHarness);
        if (!h) return;
        state.editingHarnessId = h.id;
        state.form = { ...h };
        renderAll();
        document.getElementById('harnessForm')?.scrollIntoView({ behavior: 'smooth', block: 'center' });
      };
    });

    document.querySelectorAll('[data-del-harness]').forEach(btn => {
      btn.onclick = async () => {
        const id = btn.dataset.delHarness;
        const res = await fetch(`/api/harnesses/${encodeURIComponent(id)}`, { method: 'DELETE' });
        if (res.ok) {
          const json = await res.json();
          state.data.harnesses = json.harnesses || [];
          if (state.editingHarnessId === id) state.editingHarnessId = null;
          showToast(`已移除 ${id}`);
          renderAll();
        } else {
          showToast('删除失败');
        }
      };
    });

    const cancelEdit = document.getElementById('cancelEditBtn');
    if (cancelEdit) cancelEdit.onclick = () => {
      state.editingHarnessId = null;
      state.form = { ...HARNESS_PRESETS[0], tokens: '', requests: '' };
      renderAll();
    };

    const form = document.getElementById('harnessForm');
    if (form) {
      form.onsubmit = async (e) => {
        e.preventDefault();
        const fd = new FormData(form);
        const num = key => {
          const v = String(fd.get(key) || '').trim();
          return v === '' ? null : Number(v);
        };
        const payload = {
          id: String(fd.get('id') || '').trim(),
          name: String(fd.get('name') || '').trim(),
          shortName: String(fd.get('shortName') || '').trim() || null,
          symbol: state.form.symbol || 'cpu',
          accentHex: safeHex(fd.get('accentHex'), '#38BDF8'),
          primaryLabel: String(fd.get('primaryLabel') || '').trim() || '额度',
          primaryRemainingPercent: num('primaryRemainingPercent'),
          secondaryLabel: String(fd.get('secondaryLabel') || '').trim() || null,
          secondaryRemainingPercent: num('secondaryRemainingPercent'),
          spendUSD: num('spendUSD'),
          budgetUSD: num('budgetUSD'),
          tokens: num('tokens'),
          requests: num('requests'),
          note: String(fd.get('note') || '').trim() || null,
        };
        const res = await fetch('/api/harnesses', {
          method: 'POST',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify(payload),
        });
        const json = await res.json();
        if (!res.ok) {
          showToast(json.error || '保存失败');
          return;
        }
        state.data.harnesses = json.harnesses || [];
        state.editingHarnessId = null;
        showToast(`已保存「${payload.name}」并同步至 App`);
        renderAll();
      };
    }

    const copyCurl = document.getElementById('copyCurlBtn');
    if (copyCurl) copyCurl.onclick = () => {
      navigator.clipboard?.writeText(document.getElementById('curlCode').textContent);
      showToast('已复制 curl 推送命令');
    };
    const copyJson = document.getElementById('copyJsonBtn');
    if (copyJson) copyJson.onclick = () => {
      navigator.clipboard?.writeText(document.getElementById('jsonCode').textContent);
      showToast('已复制 JSON 模板');
    };
  }

  function renderFooterHTML(data) {
    const activeAlarm = (data.alarms || []).find(a => a.isEnabled && a.nextFireAt);
    return `
      <footer class="footer-note">
        <div>ai额度计 v2.4 · 本地只读解析（Codex / Claude / AGY / Harnesses），零数据外传</div>
        <div class="mono">
          ${activeAlarm ? `提醒：${esc(activeAlarm.title)} · ${fmtShortDate(activeAlarm.nextFireAt)}` : '按需统计 · 关闭页面不占后台 CPU'}
        </div>
      </footer>`;
  }

  // Global button bindings
  document.getElementById('refreshBtn').onclick = async () => {
    await fetch('/api/refresh', { method: 'POST' }).catch(() => {});
    await fetchOverview(true);
    showToast('已刷新全平台额度与本地统计');
  };
  document.getElementById('themeBtn').onclick = () => {
    const cur = document.documentElement.getAttribute('data-theme');
    applyTheme(cur === 'dark' ? 'light' : 'dark');
  };

  applyAccent(state.tab);
  renderNav();
  fetchOverview(false);
})();
</script>
</body>
</html>
"""###
}
