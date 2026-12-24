//! Cue-Liste bearbeiten: Änderungen, Rückgängig, Wiederholen.

use super::cue::*;
use super::*;

impl Runner {
    /// Änderung an der Show: add | set | del | move | settings | renumber | paste | group | list | listdel | batch
    pub fn op(&mut self, o: &Value, now: f64) -> Result<(), String> {
        self.clock = now;
        let before = self.doc.to_string();
        let keep = (self.doc.clone(), self.playhead.clone());
        let r = self.op_inner(o, now);
        match r {
            Ok(true) => {
                self.push_undo(before);
                self.changed();
                self.live(now);
                Ok(())
            }
            Ok(false) => Ok(()),
            Err(e) => {
                self.doc = keep.0;
                self.playhead = keep.1;
                Err(e)
            }
        }
    }

    fn op_inner(&mut self, o: &Value, now: f64) -> Result<bool, String> {
        let kind = o.get("op").and_then(Value::as_str).unwrap_or("");
        let ids_of = |o: &Value| -> Vec<String> {
            o.get("ids")
                .and_then(Value::as_array)
                .map(|a| a.iter().filter_map(Value::as_str).map(String::from).collect())
                .unwrap_or_default()
        };
        match kind {
            "add" => {
                let mut c = o.get("cue").and_then(Value::as_object).cloned().unwrap_or_default();
                let next = self.doc["next"].as_i64().unwrap_or(1);
                c.insert("id".into(), json!(format!("c{next}")));
                self.doc["next"] = json!(next + 1);
                if !c.get("number").map(truthy).unwrap_or(false) {
                    let max = self
                        .cues()
                        .iter()
                        .filter_map(|x| x["number"].as_str())
                        .filter(|n| is_plain_number(n))
                        .filter_map(|n| n.parse::<f64>().ok())
                        .fold(0.0, f64::max);
                    c.insert("number".into(), json!(((max as i64) + 1).to_string()));
                }
                let mut c = clean_cue(&c)?;
                let after = o.get("after").and_then(Value::as_str).unwrap_or("");
                let i = self.index(after);
                if let Some(i) = i {
                    if s(&c, "group").is_empty() {
                        // hinter einer Gruppe: hinein, sonst auf die Ebene des Vorgängers
                        let p = self.cues()[i].as_object().unwrap();
                        let g = if s(p, "type") == "group" { s(p, "id") } else { s(p, "group") }.to_string();
                        c.insert("group".into(), json!(g));
                    }
                }
                if !c.contains_key("inlist") && s(&c, "group").is_empty() && !self.cur.is_empty() {
                    c.insert("inlist".into(), json!(self.cur));
                }
                let id = s(&c, "id").to_string();
                let at = i.map(|i| i + 1).unwrap_or(self.cues().len());
                self.cues_mut().insert(at, Value::Object(c));
                if self.playhead.is_empty() {
                    self.playhead = id.clone();
                }
                let tag = o.get("tag").map(to_text).unwrap_or_default();
                self.push(Out::Added { id, tag });
            }
            "set" => {
                // ein Cue oder mehrere auf einmal ("ids")
                let mut ids = ids_of(o);
                ids.extend(o.get("id").and_then(Value::as_str).map(String::from));
                if ids.is_empty() {
                    return Err("Cue gibt es nicht mehr".into());
                }
                for id in &ids {
                let Some(i) = self.index(id) else { return Err("Cue gibt es nicht mehr".into()) };
                let old = self.cues()[i].as_object().unwrap().clone();
                let mut merged = old.clone();
                if let Some(p) = o.get("patch").and_then(Value::as_object) {
                    for (k, v) in p {
                        merged.insert(k.clone(), v.clone());
                    }
                }
                merged.insert("id".into(), old["id"].clone());
                merged.insert("type".into(), old["type"].clone());
                let mut new = clean_cue(&merged)?;
                let g = s(&new, "group").to_string();
                if g == s(&new, "id") || (!g.is_empty() && self.cue(&g).is_none()) || self.inside(&g, id) {
                    new.insert("group".into(), json!(""));
                }
                self.cues_mut()[i] = Value::Object(new);
                }
            }
            "del" => {
                let ids = ids_of(o);
                for id in &ids {
                    self.stop(id, 0.3, now);
                }
                if ids.contains(&self.playhead) {
                    let mut nx = self.next_after(&self.playhead);
                    while let Some(n) = &nx {
                        if !ids.contains(n) {
                            break;
                        }
                        nx = self.next_after(n);
                    }
                    self.playhead = nx.unwrap_or_default();
                }
                self.cues_mut().retain(|c| !ids.iter().any(|i| c["id"].as_str() == Some(i)));
                for c in self.cues_mut() {
                    if ids.iter().any(|i| c["group"].as_str() == Some(i)) {
                        c["group"] = json!("");
                    }
                }
            }
            "move" => {
                // {"ids": [...], "before": id | ""}  ("" = ans Ende); eine Gruppe nimmt ihre Kinder mit
                let mut ids: Vec<String> = ids_of(o).into_iter().filter(|i| self.cue(i).is_some()).collect();
                let kids: Vec<String> = self
                    .all()
                    .map(|c| s(c, "id").to_string())
                    .filter(|k| !ids.contains(k) && ids.iter().any(|g| self.inside(k, g)))
                    .collect();
                ids.extend(kids);
                let before = o.get("before").and_then(Value::as_str).unwrap_or("");
                if ids.iter().any(|i| i == before) {
                    return Ok(false);
                }
                let is_moving = |c: &Value| ids.iter().any(|i| c["id"].as_str() == Some(i));
                let mut moving: Vec<Value> = self.cues().iter().filter(|c| is_moving(c)).cloned().collect();
                let rest: Vec<Value> = self.cues().iter().filter(|c| !is_moving(c)).cloned().collect();
                let i = rest.iter().position(|c| c["id"].as_str() == Some(before)).unwrap_or(rest.len());
                if let Some(g) = o.get("group") {
                    let g = g.as_str().unwrap_or("");
                    let ok = self.cue(g).is_some() && !ids.iter().any(|i| i == g);
                    for c in moving.iter_mut() {
                        let cg = c["group"].as_str().unwrap_or("").to_string();
                        if !ids.contains(&cg) {
                            c["group"] = json!(if ok { g } else { "" });
                        }
                    }
                }
                if let Some(list) = o.get("list").map(to_text) {
                    for c in moving.iter_mut().filter_map(Value::as_object_mut) {
                        if list.is_empty() { c.remove("inlist") } else { c.insert("inlist".into(), json!(list)) };
                    }
                }
                let mut all = rest[..i].to_vec();
                all.extend(moving);
                all.extend_from_slice(&rest[i..]);
                *self.cues_mut() = all;
            }
            "settings" => {
                let mut st = self.doc["settings"].as_object().cloned().unwrap_or_default();
                if let Some(p) = o.get("patch").and_then(Value::as_object) {
                    for (k, v) in p {
                        st.insert(k.clone(), v.clone());
                    }
                }
                let pt = to_f64(st.get("panicTime").unwrap_or(&Value::Null))?.max(0.0);
                st.insert("panicTime".into(), json!(pt));
                let oi = to_f64(st.get("oscIn").unwrap_or(&Value::Null))?.trunc() as i64;
                st.insert("oscIn".into(), json!(oi));
                let mut pats: Vec<Value> = Vec::new();
                for p in st.get("patches").and_then(Value::as_array).cloned().unwrap_or_default() {
                    let raw = p.get("id").map(to_text).unwrap_or_default();
                    let mut pid: String = raw.chars().filter(|c| c.is_ascii_alphanumeric() || *c == '_').collect();
                    if pid.is_empty() {
                        pid = format!("p{}", pats.len() + 1);
                    }
                    let port = match p.get("port") {
                        Some(v) if truthy(v) => to_f64(v)?.trunc() as i64,
                        _ => 8000,
                    };
                    let cut = |v: Option<&Value>, d: &str, n: usize| -> String {
                        v.map(to_text).unwrap_or_else(|| d.to_string()).chars().take(n).collect()
                    };
                    let prefix: String =
                        cut(p.get("prefix"), "", 2000).trim_matches('/').chars().take(40).collect();
                    pats.push(json!({"id": pid, "name": cut(p.get("name"), &pid, 40),
                                     "host": cut(p.get("host"), "127.0.0.1", 80), "port": port, "prefix": prefix}));
                }
                st.insert("patches".into(), Value::Array(pats));
                let mm = st.get("midiMap").and_then(Value::as_object).cloned().unwrap_or_default();
                let mut map = Map::new();
                for k in ["go", "stop", "panic", "next", "prev"] {
                    let v: String = mm.get(k).map(to_text).unwrap_or_default().chars().take(30).collect();
                    map.insert(k.into(), json!(v));
                }
                st.insert("midiMap".into(), Value::Object(map));
                self.doc["settings"] = Value::Object(st);
            }
            "renumber" => {
                // ohne Angaben: alle ab 1; sonst "ids", "start", "step"
                let ids = ids_of(o);
                let num = |k: &str, d: f64| o.get(k).and_then(Value::as_f64).unwrap_or(d);
                let (mut n, step) = (num("start", 1.0), num("step", 1.0));
                let cur = self.cur.clone();
                let hit: Vec<bool> = self
                    .all()
                    .map(|c| if ids.is_empty() { !self.hidden(c) && self.list_of(c) == cur } else { ids.iter().any(|i| i == s(c, "id")) })
                    .collect();
                for (c, _) in self.cues_mut().iter_mut().zip(hit).filter(|(_, h)| *h) {
                    c["number"] = json!(((n * 1000.0).round() / 1000.0).to_string());
                    n += step;
                }
            }
            "paste" => {
                // {"cues": [...], "after": id, "list": …}: neue Kennungen, Bezüge untereinander bleiben erhalten
                let src: Vec<Cue> = o.get("cues").and_then(Value::as_array).into_iter().flatten().filter_map(Value::as_object).cloned().collect();
                if src.is_empty() {
                    return Ok(false);
                }
                let after = o.get("after").and_then(Value::as_str).unwrap_or("");
                let parent = self.cue(after).map(|c| s(c, "group").to_string()).unwrap_or_default();
                let list = o.get("list").map(to_text).unwrap_or(self.cur.clone());
                let mut next = self.doc["next"].as_i64().unwrap_or(1);
                let mut ids: HashMap<String, String> = HashMap::new();
                for c in &src {
                    ids.insert(s(c, "id").to_string(), format!("c{next}"));
                    next += 1;
                }
                let mut new = Vec::new();
                for mut c in src {
                    let id = ids[s(&c, "id")].clone();
                    for k in ["target", "to"] {
                        if let Some(n) = ids.get(s(&c, k)) {
                            c.insert(k.into(), json!(n));
                        }
                    }
                    let up = ids.get(s(&c, "group")).cloned();
                    c.insert("group".into(), json!(up.clone().unwrap_or(parent.clone())));
                    c.insert("inlist".into(), json!(list));
                    if self.by_number(s(&c, "number")).is_some() {
                        c.insert("number".into(), json!(""));
                    }
                    c.insert("id".into(), json!(id));
                    new.push(Value::Object(clean_cue(&c)?));
                    if up.is_none() {
                        let tag = o.get("tag").map(to_text).unwrap_or_default();
                        self.push(Out::Added { id, tag });
                    }
                }
                break_cycles(&mut new);
                // hinter eine Gruppe samt Inhalt, nicht mitten hinein
                let at = self.index(after).map(|i| {
                    let n = self.cues()[i + 1..].iter().take_while(|c| self.inside(c["id"].as_str().unwrap_or(""), after)).count();
                    i + 1 + n
                });
                let at = at.unwrap_or(self.cues().len());
                self.cues_mut().splice(at..at, new);
                self.doc["next"] = json!(next);
                if self.playhead.is_empty() {
                    self.playhead = self.first_id();
                }
            }
            "group" => {
                // die gewählten Cues in eine neue Gruppe legen
                let ids: Vec<String> = ids_of(o).into_iter().filter(|i| self.cue(i).is_some()).collect();
                let top: Vec<String> = ids.iter().filter(|i| !ids.iter().any(|g| self.inside(i, g))).cloned().collect();
                let Some(first) = self.all().find(|c| top.iter().any(|t| t == s(c, "id"))).cloned() else { return Ok(false) };
                let next = self.doc["next"].as_i64().unwrap_or(1);
                let id = format!("c{next}");
                let mut g = Cue::new();
                for (k, v) in [("id", json!(id)), ("type", json!("group")), ("mode", o.get("mode").cloned().unwrap_or(json!("all"))),
                               ("name", o.get("name").cloned().unwrap_or(json!("Gruppe"))), ("group", first["group"].clone()),
                               ("inlist", first.get("inlist").cloned().unwrap_or(json!("")))] {
                    g.insert(k.into(), v);
                }
                let at = self.index(s(&first, "id")).unwrap();
                self.cues_mut().insert(at, Value::Object(clean_cue(&g)?));
                self.doc["next"] = json!(next + 1);
                let mut inner: Vec<Value> = Vec::new();
                let into = |r: &Runner, c: &Value| top.iter().any(|t| c["id"].as_str() == Some(t) || r.inside(c["id"].as_str().unwrap_or(""), t));
                let flags: Vec<bool> = self.cues().iter().map(|c| into(self, c)).collect();
                let mut rest: Vec<Value> = Vec::new();
                for (c, m) in self.cues().clone().into_iter().zip(flags) {
                    if m { inner.push(c) } else { rest.push(c) }
                }
                for c in inner.iter_mut().filter(|c| top.iter().any(|t| c["id"].as_str() == Some(t))) {
                    c["group"] = json!(id);
                }
                let at = rest.iter().position(|c| c["id"].as_str() == Some(&id)).unwrap();
                rest.splice(at + 1..at + 1, inner);
                *self.cues_mut() = rest;
                self.push(Out::Added { id, tag: o.get("tag").map(to_text).unwrap_or_default() });
            }
            "list" => {
                // Cue-Liste oder Cart anlegen ("id" fehlt) oder ändern
                let mut l = json!({});
                let given = o.get("id").map(to_text).unwrap_or_default();
                let mut lists = self.doc["lists"].as_array().cloned().unwrap_or_default();
                let i = lists.iter().position(|l| l["id"].as_str() == Some(&given));
                if let Some(i) = i {
                    l = lists[i].clone();
                }
                for (k, v) in o.get("patch").and_then(Value::as_object).into_iter().flatten() {
                    l[k] = v.clone();
                }
                let next = self.doc["next"].as_i64().unwrap_or(1);
                l["id"] = if i.is_some() { json!(given) } else { json!(format!("l{next}")) };
                let l = clean_list(&l).ok_or("Liste ohne Kennung")?;
                match i {
                    Some(i) => lists[i] = l,
                    None => {
                        self.push(Out::Added { id: s(l.as_object().unwrap(), "id").into(), tag: o.get("tag").map(to_text).unwrap_or_default() });
                        lists.push(l);
                        self.doc["next"] = json!(next + 1);
                    }
                }
                self.doc["lists"] = Value::Array(lists);
            }
            "listdel" => {
                // Liste mit allen ihren Cues löschen
                let id = o.get("id").map(to_text).unwrap_or_default();
                if id.is_empty() {
                    return Err("die Hauptliste lässt sich nicht löschen".into());
                }
                let gone: Vec<String> = self.all().filter(|c| self.list_of(c) == id).map(|c| s(c, "id").to_string()).collect();
                for c in &gone {
                    self.stop(c, 0.3, now);
                }
                if self.cur == id {
                    self.show_list("");
                }
                self.heads.remove(&id);
                self.cues_mut().retain(|c| !gone.iter().any(|g| c["id"].as_str() == Some(g)));
                let left: Vec<Value> = self.doc["lists"].as_array().into_iter().flatten().filter(|l| l["id"].as_str() != Some(&id)).cloned().collect();
                if left.is_empty() {
                    self.doc.as_object_mut().unwrap().remove("lists");
                } else {
                    self.doc["lists"] = Value::Array(left);
                }
            }
            "batch" => {
                // mehrere Änderungen, die zusammen rückgängig gemacht werden
                let mut any = false;
                for sub in o.get("ops").and_then(Value::as_array).into_iter().flatten() {
                    any |= self.op_inner(sub, now)?;
                }
                return Ok(any);
            }
            other => return Err(format!("unbekannte Änderung {other}")),
        }
        Ok(true)
    }

    pub fn undo_last(&mut self) {
        let Some(snap) = self.undo.pop() else { return };
        self.redo.push(self.doc.to_string());
        self.put_back(&snap);
    }

    pub fn redo_last(&mut self) {
        let Some(snap) = self.redo.pop() else { return };
        self.undo.push(self.doc.to_string());
        self.put_back(&snap);
    }

    fn put_back(&mut self, snap: &str) {
        let d: Value = serde_json::from_str(snap).unwrap_or(Value::Null);
        let name = self.doc["name"].as_str().unwrap_or("show").to_string();
        self.doc = normalize(&d, &name);
        self.fix_heads();
        self.changed();
    }

    /// Zeiger und angezeigte Liste müssen auf etwas zeigen, das es gibt
    pub(super) fn fix_heads(&mut self) {
        if !self.cur.is_empty() && !self.doc["lists"].as_array().is_some_and(|a| a.iter().any(|l| l["id"] == self.cur)) {
            self.cur.clear();
            self.playhead = self.heads.remove("").unwrap_or_default();
        }
        if self.cue(&self.playhead).is_none() {
            self.playhead = self.first_id();
        }
    }
}
