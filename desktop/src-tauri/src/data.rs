//! Local data adapters. The upstream parsers and file format are documented in docs/desktop.
use chrono::{DateTime, Utc};
use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::{
    collections::{BTreeMap, HashMap},
    env, fs,
    io::{BufRead, BufReader, Read, Seek, SeekFrom},
    path::{Path, PathBuf},
    sync::atomic::{AtomicU64, Ordering},
};
use walkdir::WalkDir;

const QUOTA_TAIL: u64 = 512 * 1024;
const HARNESS_LIMIT: u64 = 128 * 1024;

#[derive(Clone, Debug, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct Provider {
    pub id: String,
    pub name: String,
    pub short_name: String,
    pub accent_hex: Option<String>,
    pub primary_label: Option<String>,
    pub primary_remaining_percent: Option<f64>,
    pub primary_resets_at: Option<DateTime<Utc>>,
    pub secondary_label: Option<String>,
    pub secondary_remaining_percent: Option<f64>,
    pub secondary_resets_at: Option<DateTime<Utc>>,
    #[serde(alias = "spendUSD")]
    pub spend_usd: Option<f64>,
    #[serde(alias = "budgetUSD")]
    pub budget_usd: Option<f64>,
    pub note: Option<String>,
    pub updated_at: Option<DateTime<Utc>>,
    pub source: String,
}

fn builtins() -> BTreeMap<String, Provider> {
    [
        ("codex", "Codex", "Codex", "#557ee7"),
        ("claude", "Claude", "Claude", "#c77453"),
        ("agy", "Antigravity", "AGY", "#319478"),
    ]
    .into_iter()
    .map(|(id, name, short, color)| {
        (
            id.into(),
            Provider {
                id: id.into(),
                name: name.into(),
                short_name: short.into(),
                accent_hex: Some(color.into()),
                primary_label: Some("5 小时".into()),
                secondary_label: Some("每周".into()),
                ..Default::default()
            },
        )
    })
    .collect()
}

fn home() -> PathBuf {
    env::var_os(if cfg!(windows) { "USERPROFILE" } else { "HOME" })
        .filter(|value| !value.is_empty())
        .map(PathBuf::from)
        .unwrap_or_default()
}

fn configured(name: &str, fallback: impl FnOnce() -> PathBuf) -> PathBuf {
    env::var_os(name)
        .filter(|value| !value.is_empty())
        .map(PathBuf::from)
        .unwrap_or_else(fallback)
}

fn codex_sessions() -> PathBuf {
    configured("CODEX_HOME", || home().join(".codex")).join("sessions")
}

fn claude_projects() -> PathBuf {
    configured("CLAUDE_CONFIG_DIR", || home().join(".claude")).join("projects")
}

pub fn harness_dir() -> PathBuf {
    configured("AI_QUOTA_BAR_HARNESS_DIR", || {
        if cfg!(windows) {
            configured("APPDATA", || home().join("AppData/Roaming"))
        } else {
            configured("XDG_CONFIG_HOME", || home().join(".config"))
        }
        .join("ai-quota-bar/harnesses")
    })
}

fn paths(root: &Path, extension: &'static str, depth: usize) -> impl Iterator<Item = WalkDirEntry> {
    WalkDir::new(root)
        .max_depth(depth)
        .into_iter()
        .filter_entry(|entry| !entry.file_type().is_symlink())
        .filter_map(Result::ok)
        .filter(move |entry| {
            entry.file_type().is_file()
                && entry.path().extension().is_some_and(|ext| ext == extension)
        })
}

use walkdir::DirEntry as WalkDirEntry;

fn date(value: &Value) -> Option<DateTime<Utc>> {
    DateTime::parse_from_rfc3339(value.as_str()?)
        .ok()
        .map(Into::into)
}

fn number(value: &Value) -> Option<f64> {
    value
        .as_f64()
        .or_else(|| value.as_str()?.parse().ok())
        .filter(|n| n.is_finite())
}

fn decode_codex_quota(row: &Value) -> Option<Provider> {
    let payload = &row["payload"];
    if row["type"] != "event_msg" || payload["type"] != "token_count" {
        return None;
    }
    let limit = &payload["rate_limits"];
    if limit["limit_id"].as_str().is_some_and(|id| id != "codex") {
        return None;
    }
    let mut provider = builtins().remove("codex")?;
    for window in [&limit["primary"], &limit["secondary"]] {
        let minutes = number(&window["window_minutes"])
            .or_else(|| number(&window["windowDurationMins"]))
            .or_else(|| number(&window["limit_window_seconds"]).map(|value| value / 60.0));
        let used = number(&window["used_percent"]).or_else(|| number(&window["usedPercent"]));
        let seconds = number(&window["resets_at"])
            .or_else(|| number(&window["reset_at"]))
            .or_else(|| number(&window["resetsAt"]));
        let remaining = used.map(|usage| 100.0 - usage.clamp(0.0, 100.0));
        let reset = seconds.and_then(|seconds| DateTime::from_timestamp(seconds as i64, 0));
        match minutes {
            Some(300.0) => {
                provider.primary_remaining_percent = remaining;
                provider.primary_resets_at = reset;
            }
            Some(10080.0) => {
                provider.secondary_remaining_percent = remaining;
                provider.secondary_resets_at = reset;
            }
            _ => {}
        }
    }
    if provider.primary_remaining_percent.is_none()
        && provider.secondary_remaining_percent.is_none()
    {
        return None;
    }
    provider.updated_at = Some(date(&row["timestamp"])?);
    provider.source = "Codex 本地会话".into();
    Some(provider)
}

fn read_quota_tail(path: &Path) -> Option<Provider> {
    let mut file = fs::File::open(path).ok()?;
    let offset = file.metadata().ok()?.len().saturating_sub(QUOTA_TAIL);
    if offset > 0 {
        file.seek(SeekFrom::Start(offset - 1)).ok()?;
    }
    let mut bytes = Vec::new();
    file.take(QUOTA_TAIL + 1).read_to_end(&mut bytes).ok()?;
    let mut lines = bytes.split(|byte| *byte == b'\n');
    if offset > 0 {
        lines.next();
    }
    lines
        .rev()
        .filter(|line| line.windows(13).any(|part| part == b"\"rate_limits\""))
        .filter_map(|line| serde_json::from_slice::<Value>(line).ok())
        .find_map(|row| decode_codex_quota(&row))
}

fn local_codex(root: &Path) -> Option<Provider> {
    let mut recent: Vec<_> = paths(root, "jsonl", 5)
        .filter_map(|file| Some((file.metadata().ok()?.modified().ok()?, file.into_path())))
        .collect();
    recent.sort_unstable_by(|a, b| b.cmp(a));
    recent
        .iter()
        .take(24)
        .filter_map(|(_, path)| read_quota_tail(path))
        .max_by_key(|provider| provider.updated_at)
}

fn read_harness(path: &Path) -> Option<Provider> {
    let file = fs::File::open(path).ok()?;
    let mut bytes = Vec::new();
    file.take(HARNESS_LIMIT + 1).read_to_end(&mut bytes).ok()?;
    if bytes.len() as u64 > HARNESS_LIMIT {
        return None;
    }
    let json = bytes.strip_prefix(&[0xef, 0xbb, 0xbf]).unwrap_or(&bytes);
    let mut provider: Provider = serde_json::from_slice(json).ok()?;
    if provider.id.trim().is_empty() {
        provider.id = path.file_stem()?.to_str()?.to_string();
    }
    if provider.id.len() > 64
        || !provider
            .id
            .bytes()
            .all(|c| c.is_ascii_alphanumeric() || b"_-.".contains(&c))
    {
        return None;
    }
    provider.id.make_ascii_lowercase();
    if provider.name.trim().is_empty() {
        provider.name.clone_from(&provider.id);
    }
    if provider.short_name.trim().is_empty() {
        provider.short_name.clone_from(&provider.name);
    }
    for percent in [
        &mut provider.primary_remaining_percent,
        &mut provider.secondary_remaining_percent,
    ] {
        *percent = percent.filter(|value| (0.0..=100.0).contains(value));
    }
    provider.spend_usd = provider.spend_usd.filter(|value| *value >= 0.0);
    provider.budget_usd = provider.budget_usd.filter(|value| *value > 0.0);
    if provider.primary_remaining_percent.is_none()
        && provider.secondary_remaining_percent.is_none()
        && provider.spend_usd.is_none()
    {
        return None;
    }
    provider.source = "JSON Harness".into();
    Some(provider)
}

pub fn load_providers() -> Vec<Provider> {
    let mut providers = builtins();
    let mut files: Vec<_> = paths(&harness_dir(), "json", 1)
        .map(WalkDirEntry::into_path)
        .collect();
    files.sort();
    for path in files {
        if let Some(provider) = read_harness(&path) {
            let id = provider.id.clone();
            if !providers.contains_key(&id) || providers[&id].source.is_empty() {
                providers.insert(id, provider);
            }
        }
    }
    if let Some(provider) = local_codex(&codex_sessions()) {
        providers.insert(provider.id.clone(), provider);
    }
    let mut result: Vec<_> = ["codex", "claude", "agy"]
        .iter()
        .filter_map(|id| providers.remove(*id))
        .collect();
    result.extend(providers.into_values());
    result
}

#[derive(Clone, Copy, Debug, Default, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Bucket {
    pub start_ms: i64,
    pub tokens: u64,
    pub events: u64,
    pub estimated_usd: f64,
    pub unpriced_events: u64,
}

#[derive(Clone, Copy, Default)]
struct Event {
    time: i64,
    input: u64,
    cached: u64,
    write5: u64,
    write60: u64,
    output: u64,
    usd: Option<f64>,
}

impl Event {
    fn tokens(self) -> u64 {
        [
            self.input,
            self.cached,
            self.write5,
            self.write60,
            self.output,
        ]
        .into_iter()
        .fold(0, u64::saturating_add)
    }

    fn price(&mut self, model: &str) {
        // Selected API-equivalent reference rates ported from LocalUsageCostScanner.swift.
        let rates = match model {
            "gpt-5.5" => [5.0, 0.50, 0.0, 0.0, 30.0],
            "gpt-5.4" => [2.50, 0.25, 0.0, 0.0, 15.0],
            "gpt-5.4-mini" => [0.75, 0.075, 0.0, 0.0, 4.50],
            "gpt-5.3-codex" | "gpt-5.2" => [1.75, 0.175, 0.0, 0.0, 14.0],
            "gpt-6.2-astra" => [8.0, 0.40, 0.0, 0.0, 40.0],
            "gpt-6.2-sol" | "gpt-6.1-sol" => [2.0, 0.10, 0.0, 0.0, 10.0],
            model
                if model.starts_with("claude-opus-4-6") || model.starts_with("claude-opus-4-5") =>
            {
                [5.0, 0.50, 6.25, 10.0, 25.0]
            }
            model if model.starts_with("claude-sonnet-4") => [3.0, 0.30, 3.75, 6.0, 15.0],
            model if model.starts_with("claude-haiku-4") => [1.0, 0.10, 1.25, 2.0, 5.0],
            _ => return,
        };
        let tokens = [
            self.input,
            self.cached,
            self.write5,
            self.write60,
            self.output,
        ];
        self.usd = Some(
            tokens
                .into_iter()
                .zip(rates)
                .map(|(tokens, rate)| tokens as f64 * rate)
                .sum::<f64>()
                / 1_000_000.0,
        );
    }
}

fn tokens(value: &Value, name: &str) -> u64 {
    value[name].as_u64().unwrap_or(0)
}

fn codex_tokens(value: &Value) -> [u64; 3] {
    [
        tokens(value, "input_tokens"),
        tokens(value, "cached_input_tokens"),
        tokens(value, "output_tokens"),
    ]
}

fn codex_event(row: &Value, model: &mut String, previous: &mut Option<[u64; 3]>) -> Option<Event> {
    let payload = &row["payload"];
    if row["type"] == "turn_context" {
        if let Some(new_model) = payload["model"].as_str().filter(|value| !value.is_empty()) {
            model.clear();
            model.push_str(new_model);
        }
    }
    if row["type"] != "event_msg" || payload["type"] != "token_count" {
        return None;
    }
    let time = date(&row["timestamp"])?.timestamp_millis();
    let info = &payload["info"];
    let last = info["last_token_usage"]
        .is_object()
        .then(|| codex_tokens(&info["last_token_usage"]));
    let [input, cached, output] = if info["total_token_usage"].is_object() {
        let total = codex_tokens(&info["total_token_usage"]);
        match previous.replace(total) {
            Some(old) if old == total => return None,
            Some(old) if old[0] <= total[0] && old[2] <= total[2] => {
                std::array::from_fn(|i| total[i].saturating_sub(old[i]))
            }
            Some(_) | None => last.unwrap_or(total),
        }
    } else {
        last?
    };
    let mut event = Event {
        time,
        input: input.saturating_sub(cached),
        cached: cached.min(input),
        output,
        ..Default::default()
    };
    event.price(model);
    (event.tokens() > 0).then_some(event)
}

fn claude_event(row: &Value) -> Option<(Option<&str>, Event)> {
    let time = date(&row["timestamp"])?.timestamp_millis();
    let message = &row["message"];
    let usage = &message["usage"];
    if message["model"] == "<synthetic>" || !usage.is_object() {
        return None;
    }
    let write60 = tokens(&usage["cache_creation"], "ephemeral_1h_input_tokens");
    let write5 = tokens(&usage["cache_creation"], "ephemeral_5m_input_tokens")
        .max(tokens(usage, "cache_creation_input_tokens").saturating_sub(write60));
    let mut event = Event {
        time,
        input: tokens(usage, "input_tokens"),
        cached: tokens(usage, "cache_read_input_tokens"),
        write5,
        write60,
        output: tokens(usage, "output_tokens"),
        ..Default::default()
    };
    event.price(message["model"].as_str().unwrap_or_default());
    (event.tokens() > 0).then(|| (message["id"].as_str().filter(|id| !id.is_empty()), event))
}

pub fn scan_usage(
    provider: &str,
    start: Option<i64>,
    end: i64,
    generation: &AtomicU64,
    ticket: u64,
) -> Option<Vec<Bucket>> {
    scan_usage_at(
        provider,
        start,
        end,
        &codex_sessions(),
        &claude_projects(),
        || generation.load(Ordering::Relaxed) != ticket,
    )
}

fn scan_usage_at(
    provider: &str,
    start: Option<i64>,
    end: i64,
    codex: &Path,
    claude: &Path,
    canceled: impl Fn() -> bool,
) -> Option<Vec<Bucket>> {
    let root = match provider {
        "codex" => codex,
        "claude" => claude,
        _ => return None,
    };
    if !root.is_dir() {
        return None;
    }
    let mut events = Vec::new();
    let mut messages = HashMap::<String, Event>::new();
    for file in paths(root, "jsonl", 20) {
        if canceled() {
            return None;
        }
        let Ok(file) = fs::File::open(file.path()) else {
            continue;
        };
        let mut model = String::new();
        let mut previous = None;
        let reader = BufReader::new(file);
        for line in reader.split(b'\n') {
            if canceled() {
                return None;
            }
            let Ok(line) = line else { break };
            let needles: &[&[u8]] = if provider == "codex" {
                &[b"\"token_count\"", b"\"turn_context\""]
            } else {
                &[b"\"usage\""]
            };
            if !needles
                .iter()
                .any(|needle| line.windows(needle.len()).any(|part| part == *needle))
            {
                continue;
            }
            let Ok(row) = serde_json::from_slice::<Value>(&line) else {
                continue;
            };
            if provider == "codex" {
                if let Some(event) = codex_event(&row, &mut model, &mut previous) {
                    events.push(event);
                }
            } else if let Some((id, event)) = claude_event(&row) {
                if let Some(id) = id {
                    let original = messages.entry(id.into()).or_insert(event);
                    if event.tokens() > original.tokens() {
                        *original = event;
                    }
                } else {
                    events.push(event);
                }
            }
        }
    }
    events.extend(messages.into_values());
    events.retain(|event| event.time <= end && start.is_none_or(|start| event.time >= start));
    let first = start
        .or_else(|| events.iter().map(|event| event.time).min())
        .unwrap_or(end);
    let width = (end.saturating_sub(first).max(1) + 11) / 12;
    let mut buckets: Vec<_> = (0..12)
        .map(|i| Bucket {
            start_ms: first + i * width,
            ..Default::default()
        })
        .collect();
    for event in events {
        let index = ((event.time - first) / width).min(11) as usize;
        let bucket = &mut buckets[index];
        bucket.tokens = bucket.tokens.saturating_add(event.tokens());
        bucket.events += 1;
        bucket.estimated_usd += event.usd.unwrap_or(0.0);
        bucket.unpriced_events += u64::from(event.usd.is_none());
    }
    Some(buckets)
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn accepts_upstream_harness_budget_keys() {
        let provider: Provider = serde_json::from_value(json!({
            "id": "example", "spendUSD": 12.5, "budgetUSD": 20
        }))
        .unwrap();
        assert_eq!(provider.spend_usd, Some(12.5));
        assert_eq!(provider.budget_usd, Some(20.0));
        assert_eq!(serde_json::to_value(provider).unwrap()["spendUsd"], 12.5);
    }

    #[test]
    fn matches_windows_by_duration_and_preserves_fractional_quota() {
        let result = decode_codex_quota(&json!({
            "timestamp":"2026-12-03T00:00:00Z","type":"event_msg",
            "payload":{"type":"token_count","rate_limits":{
                "primary":{"window_minutes":10080,"used_percent":99.6},
                "secondary":{"windowDurationMins":300,"usedPercent":40}
            }}
        }))
        .unwrap();
        assert_eq!(result.primary_remaining_percent, Some(60.0));
        assert!((result.secondary_remaining_percent.unwrap() - 0.4).abs() < 1e-9);
    }

    #[test]
    fn repeated_codex_totals_are_not_counted_twice() {
        let row = json!({"timestamp":"2026-12-03T00:00:00Z","type":"event_msg",
        "payload":{"type":"token_count","info":{
          "total_token_usage":{"input_tokens":120,"cached_input_tokens":40,"output_tokens":20},
          "last_token_usage":{"input_tokens":100,"cached_input_tokens":40,"output_tokens":20}
        }}});
        let mut model = "gpt-5.4".to_string();
        let mut previous = None;
        let first = codex_event(&row, &mut model, &mut previous).unwrap();
        assert_eq!(first.tokens(), 120);
        assert!(first.usd.is_some());
        assert!(codex_event(&row, &mut model, &mut previous).is_none());
    }
}
