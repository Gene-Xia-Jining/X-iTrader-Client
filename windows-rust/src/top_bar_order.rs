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

/// 已知键（默认序）。左区：退出、最小化、全屏、更多；中区：导航；右区：自动交易、服务器、主题、版本。
pub fn default_keys() -> Vec<String> {
    ["quit", "minimize", "zoom", "more", "sim", "live", "log", "autoTrade", "server", "theme", "version"]
        .iter().map(|s| s.to_string()).collect()
}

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

impl TopBarOrder {
    pub fn load() -> Self {
        let known = default_keys();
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
                // 全新默认：quit, minimize, zoom, more | sim, live, log | 右区
                (known.clone(), 4, 7)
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
        match zone {
            TopBarZone::Lead => self.order[..self.lead_end].to_vec(),
            TopBarZone::Center => self.order[self.lead_end..self.center_end].to_vec(),
            TopBarZone::Trailing => self.order[self.center_end..].to_vec(),
        }
    }
}
