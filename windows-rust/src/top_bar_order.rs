//! 顶栏药丸排列的纯逻辑（对应原 TopBarOrder.cs）。
//! 存档形态与 mac 壳一致：一份全局序 + 两个分界，编码为
//! "leadEnd,centerEnd,key1,key2,..."。跨区拖动只挪分界。

use crate::prefs;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum TopBarZone { Lead, Center, Trailing }

const STORE_KEY: &str = "window.topBarOrder";

fn encode(order: &[String], lead_end: usize, center_end: usize) -> String {
    format!("{lead_end},{center_end},{}", order.join(","))
}

/// 默认键（默认序）。左区：退出、最小化、全屏、版本；中区：导航 + ⋯；右区：自动交易、服务器、主题。
pub fn default_keys() -> Vec<String> {
    ["quit", "minimize", "zoom", "version", "sim", "live", "more", "autoTrade", "server", "theme"]
        .iter().map(|s| s.to_string()).collect()
}

/// 旧存档遗留、不再显示在顶栏的键：系统日志已收进「⋯」菜单。
/// 仍保留在已知键里让旧档解码不丢项，但渲染时隐藏、也不参与默认序判定。
pub const LEGACY_KEYS: [&str; 1] = ["log"];

/// 全部已知键：默认序 + 旧档遗留的隐藏键。
fn all_keys() -> Vec<String> {
    let mut keys = default_keys();
    for k in LEGACY_KEYS {
        keys.push(k.to_string());
    }
    keys
}

/// 默认分界：左区 4 枚、中区 3 枚。
pub const DEFAULT_LEAD_END: usize = 4;
pub const DEFAULT_CENTER_END: usize = 7;

/// 本次改序前的默认可见序：版本在右区末尾、⋯ 在左区末尾、中区含系统日志。
/// 可见排列仍等于它时跟随新默认，用户拖过的排列不动。
fn previous_visible_order() -> Vec<String> {
    ["quit", "minimize", "zoom", "more", "sim", "live", "autoTrade", "server", "theme", "version"]
        .iter().map(|s| s.to_string()).collect()
}

/// 本次改序前的默认分界。
fn previous_visible_bounds() -> (usize, usize) { (4, 6) }

/// 整体默认序一次性迁移标记：只归一仍停在上一版默认序的存档，
/// 用户拖过的排列不介入，迁完落标记，避免之后刻意拖回旧序又被改回。
const TUNE_KEY: &str = "window.topBarOrder.didTuneLayout";

/// 解码存档。缺失/损坏返回 None。
pub fn decode(serialized: Option<&str>, known: &[String]) -> Option<(Vec<String>, usize, usize)> {
    let raw = serialized?;
    if raw.trim().is_empty() { return None; }
    let parts: Vec<&str> = raw.split(',').collect();
    if parts.len() < 2 { return None; }
    let lead: usize = parts[0].parse().ok()?;
    let center: usize = parts[1].parse().ok()?;

    let mut clean = Vec::new();
    for key in &parts[2..] {
        if known.iter().any(|k| k == key) && !clean.iter().any(|k: &String| k == key) {
            clean.push(key.to_string());
        }
    }
    let order = sanitize(&clean, known);
    let lead = lead.min(order.len());
    let center = center.max(lead).min(order.len());
    Some((order, lead, center))
}

fn sanitize(order: &[String], known: &[String]) -> Vec<String> {
    let mut clean = Vec::new();
    for key in order {
        if known.contains(key) && !clean.contains(key) {
            clean.push(key.clone());
        }
    }
    for key in known {
        if !clean.contains(key) {
            clean.push(key.clone());
        }
    }
    clean
}

pub struct TopBarOrder {
    pub order: Vec<String>,
    pub lead_end: usize,
    pub center_end: usize,
    known: Vec<String>,
}

/// 去掉隐藏旧项后的可见排列（分区边界按各区内可见项数重算），
/// 用来判定「排列是否仍等于上一版默认序」。
fn visible_projection(order: &[String], lead_end: usize, center_end: usize) -> (Vec<String>, usize, usize) {
    let end = center_end.min(order.len());
    let lead_n = lead_end.min(end);
    let is_hidden = |k: &String| LEGACY_KEYS.iter().any(|h| h == k);
    let mut visible: Vec<String> = order[..lead_n].iter().filter(|k| !is_hidden(k)).cloned().collect();
    let lead_visible = visible.len();
    visible.extend(order[lead_n..end].iter().filter(|k| !is_hidden(k)).cloned());
    let center_visible = visible.len();
    visible.extend(order[end..].iter().filter(|k| !is_hidden(k)).cloned());
    (visible, lead_visible, center_visible)
}

impl TopBarOrder {
    pub fn load() -> Self {
        let known = all_keys();
        let raw = prefs::get(&STORE_KEY);

        // 窗控两枚（退出之外的「最小化」「全屏」）是后加的键。
        // decode 会把缺失键补到尾部，所以老档判断必须看迁移前的原始存档串，
        // 不能看 decode 结果（那时两枚已被补齐，永远「存在」）。
        // 老档把它们从尾部摘出、插到退出之后，保留用户既有整体排列；只迁
        // 一次，否则用户主动把窗控拖走后每次启动都会被重新插回退出旁。
        let migrated_key = "window.topBarOrder.windowControls";
        let already_migrated = prefs::get(migrated_key).is_some();
        let is_legacy = raw.as_deref().is_some_and(|s| !s.contains("zoom"));
        let need_migrate = !already_migrated && is_legacy;

        let (mut order, mut lead_end, mut center_end) =
            if let Some(parsed) = decode(raw.as_deref(), &known) {
                parsed
            } else {
                // 全新默认：quit, minimize, zoom, version | sim, live, more | 右区
                (known.clone(), DEFAULT_LEAD_END, DEFAULT_CENTER_END)
            };

        if need_migrate {
            // 摘掉 decode 补到尾部的两枚，再插到退出之后。
            order.retain(|k| k != "minimize" && k != "zoom");
            if let Some(quit_pos) = order.iter().position(|k| k == "quit") {
                let at = quit_pos + 1;
                order.insert(at, "minimize".into());
                order.insert(at + 1, "zoom".into());
                // quit 落在哪个区，两枚新窗控就跟着进哪个区；原先在尾部的
                // 补齐项已经越过了所有分界，这里按插回位置整体后移两格。
                if at <= lead_end {
                    lead_end += 2;
                    center_end += 2;
                } else if at <= center_end {
                    center_end += 2;
                }
                lead_end = lead_end.min(order.len());
                center_end = center_end.max(lead_end).min(order.len());
            }
        }
        if !already_migrated {
            prefs::set(migrated_key, "1");
        }
        // 三区默认序改过（版本进左区、⋯ 进中区、系统日志收进「⋯」菜单）：
        // 可见排列仍等于上一版默认时换成新默认；用户拖过的排列不动。只迁一次，
        // 迁完落标记，避免用户之后刻意拖回旧序每次启动又被改回去。
        if prefs::get(TUNE_KEY).is_none() {
            prefs::set(TUNE_KEY, "1");
            let visible = visible_projection(&order, lead_end, center_end);
            let (prev_lead, prev_center) = previous_visible_bounds();
            if visible.0 == previous_visible_order()
                && visible.1 == prev_lead
                && visible.2 == prev_center
            {
                order = known.clone();
                lead_end = DEFAULT_LEAD_END;
                center_end = DEFAULT_CENTER_END;
            }
        }
        Self { order, lead_end, center_end, known }
    }

    pub fn save(&self) {
        prefs::set(&STORE_KEY, &encode(&self.order, self.lead_end, self.center_end));
    }

    /// 把 key 落到目标区第 visible_index 位（插到该项之前）。
    pub fn move_item(&mut self, key: &str, zone: TopBarZone, visible_index: usize, visible_zone: &[String]) {
        let Some(old_pos) = self.order.iter().position(|k| k == key) else { return; };
        let anchors: Vec<String> = visible_zone.iter().filter(|k| k.as_str() != key).cloned().collect();
        let mut next = self.order.clone();
        next.remove(old_pos);
        let mut lead = self.lead_end - usize::from(old_pos < self.lead_end);
        let mut center = self.center_end - usize::from(old_pos < self.center_end);

        let anchor_pos = anchors.get(visible_index).and_then(|a| next.iter().position(|k| k == a));
        let last_pos = anchors.last().and_then(|a| next.iter().position(|k| k == a));
        let insert_at = match (anchor_pos, last_pos) {
            (Some(p), _) => p,
            (None, Some(p)) => p + 1,
            (None, None) => match zone { TopBarZone::Lead => lead, TopBarZone::Center => center, _ => next.len() },
        };
        match zone {
            TopBarZone::Lead => { lead += 1; center += 1; }
            TopBarZone::Center => { center += 1; }
            TopBarZone::Trailing => {}
        }
        next.insert(insert_at.min(next.len()), key.to_string());
        self.order = sanitize(&next, &self.known);
        self.lead_end = lead.min(self.order.len());
        self.center_end = center.max(self.lead_end).min(self.order.len());
    }

    pub fn zone_of(&self, key: &str) -> TopBarZone {
        match self.order.iter().position(|k| k == key) {
            Some(i) if i < self.lead_end => TopBarZone::Lead,
            Some(i) if i < self.center_end => TopBarZone::Center,
            _ => TopBarZone::Trailing,
        }
    }

    pub fn visible_in(&self, zone: TopBarZone) -> Vec<String> {
        let raw = match zone {
            TopBarZone::Lead => &self.order[..self.lead_end],
            TopBarZone::Center => &self.order[self.lead_end..self.center_end],
            TopBarZone::Trailing => &self.order[self.center_end..],
        };
        raw.iter()
            .filter(|k| !LEGACY_KEYS.iter().any(|h| h == k))
            .cloned()
            .collect()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn default_order_matches_layout() {
        let keys = default_keys();
        assert_eq!(keys.len(), 10);
        assert_eq!(keys[..4], ["quit", "minimize", "zoom", "version"]);
        assert_eq!(keys[4..7], ["sim", "live", "more"]);
        assert_eq!(keys[7..], ["autoTrade", "server", "theme"]);
    }

    #[test]
    fn visible_projection_drops_hidden_log_and_rebuilds_bounds() {
        // 旧默认序（含隐藏 log）投影后边界按可见项数收缩
        let old = ["quit", "minimize", "zoom", "more", "sim", "live", "log",
                   "autoTrade", "server", "theme", "version"];
        let order: Vec<String> = old.iter().map(|s| s.to_string()).collect();
        let (visible, lead, center) = visible_projection(&order, 4, 7);
        assert_eq!(visible,
            ["quit", "minimize", "zoom", "more", "sim", "live",
             "autoTrade", "server", "theme", "version"]);
        assert_eq!((lead, center), (4, 6));
    }

    #[test]
    fn visible_projection_matches_previous_default() {
        let old = ["quit", "minimize", "zoom", "more", "sim", "live", "log",
                   "autoTrade", "server", "theme", "version"];
        let order: Vec<String> = old.iter().map(|s| s.to_string()).collect();
        let (visible, lead, center) = visible_projection(&order, 4, 7);
        assert_eq!(visible, previous_visible_order());
        assert_eq!((lead, center), previous_visible_bounds());
    }

    #[test]
    fn visible_projection_detects_user_arranged_order() {
        // 用户拖过：⋯ 在模拟交易之前
        let dragged = ["quit", "minimize", "zoom", "sim", "more", "live", "log",
                       "autoTrade", "server", "theme", "version"];
        let order: Vec<String> = dragged.iter().map(|s| s.to_string()).collect();
        let (visible, lead, center) = visible_projection(&order, 3, 6);
        assert!(visible != previous_visible_order()
            || (lead, center) != previous_visible_bounds());
    }
}
