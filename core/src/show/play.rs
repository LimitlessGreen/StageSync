//! Ablauf: Cues auslösen, Ketten, Gruppen, Playlists, Anhalten, Pause.

use super::cue::*;
use super::*;

/// was `tick` als Nächstes zu tun hat
enum Task {
    Step(u64),
    Master,
    /// Nachlauf ist um: Nachfolger starten
    Pend(usize),
    Rate,
    /// Playlist: Überblendung in den nächsten Titel
    Track(u64),
    /// Gruppen, in denen nichts mehr läuft, abschließen
    Settle,
}

/// Ausgang eines Cues
pub(super) enum Run {
    /// so lange, danach zu Ende (0 = sofort fertig)
    For(f64),
    /// bis ihn jemand anhält
    Open,
    /// bis in der Gruppe nichts mehr läuft
    Group,
    /// solange die Abspielstelle läuft
    File,
}

impl Runner {
    // ------------------------------------------------------------ Aufbau der Liste
    pub(super) fn cues(&self) -> &Vec<Value> {
        self.doc["cues"].as_array().expect("cues")
    }
    pub(super) fn cues_mut(&mut self) -> &mut Vec<Value> {
        self.doc["cues"].as_array_mut().expect("cues")
    }
    pub(super) fn all(&self) -> impl DoubleEndedIterator<Item = &Cue> {
        self.cues().iter().filter_map(Value::as_object)
    }
    pub fn cue(&self, id: &str) -> Option<&Cue> {
        self.all().find(|c| s(c, "id") == id)
    }
    pub(super) fn by_number(&self, num: &str) -> Option<&Cue> {
        self.all().find(|c| s(c, "number") == num)
    }
    pub(super) fn index(&self, id: &str) -> Option<usize> {
        self.cues().iter().position(|c| c["id"].as_str() == Some(id))
    }
    pub(super) fn children(&self, gid: &str) -> Vec<Cue> {
        self.all().filter(|c| s(c, "group") == gid).cloned().collect()
    }
    /// die Gruppen über einem Cue, von innen nach außen
    fn parents<'a>(&'a self, c: &'a Cue) -> impl Iterator<Item = &'a Cue> {
        let up = |c: &Cue| Some(s(c, "group")).filter(|g| !g.is_empty()).and_then(|g| self.cue(g));
        std::iter::successors(up(c), move |g| up(g))
    }
    /// liegt `id` in der Gruppe `gid` (auch tiefer)?
    pub(super) fn inside(&self, id: &str, gid: &str) -> bool {
        self.cue(id).is_some_and(|c| self.parents(c).any(|g| s(g, "id") == gid))
    }
    pub(super) fn list_of(&self, c: &Cue) -> String {
        self.parents(c).last().map(|g| s(g, "inlist")).unwrap_or(s(c, "inlist")).to_string()
    }
    pub(super) fn is_cart(&self, list: &str) -> bool {
        self.doc["lists"].as_array().is_some_and(|a| a.iter().any(|l| l["id"] == list && l["kind"] == "cart"))
    }
    /// Wird der Cue von seiner Gruppe gestartet? Dann geht der Zeiger an ihm vorbei.
    pub(super) fn hidden(&self, c: &Cue) -> bool {
        self.parents(c).any(|g| s(g, "mode") != "first")
    }
    pub(super) fn first_id(&self) -> String {
        self.all().find(|c| self.cur == self.list_of(c)).map(|c| s(c, "id").to_string()).unwrap_or_default()
    }
    pub(super) fn last_id(&self) -> Option<String> {
        self.all().rev().find(|c| !self.hidden(c) && self.cur == self.list_of(c)).map(|c| s(c, "id").to_string())
    }
    /// Nächster Cue in Listenreihenfolge; was eine Gruppe selbst startet, wird übersprungen.
    pub(super) fn next_after(&self, id: &str) -> Option<String> {
        let i = self.index(id)?;
        let list = self.list_of(self.cues()[i].as_object()?);
        let mut rest = self.cues()[i + 1..].iter().filter_map(Value::as_object);
        rest.find(|c| !self.hidden(c) && self.list_of(c) == list).map(|c| s(c, "id").to_string())
    }
    pub(super) fn prev_before(&self, id: &str) -> Option<String> {
        let i = self.index(id)?;
        let list = self.list_of(self.cues()[i].as_object()?);
        let mut rest = self.cues()[..i].iter().rev().filter_map(Value::as_object);
        rest.find(|c| !self.hidden(c) && self.list_of(c) == list).map(|c| s(c, "id").to_string())
    }
    /// Wen „weiter“/„folgt“ startet: das nächste Geschwister. Am Ende einer „der Reihe nach“-Gruppe geht es hinter ihr
    /// weiter; in den anderen Gruppen und in Carts gibt es keine Ketten nach außen.
    pub(super) fn chain_next(&self, c: &Cue) -> Option<String> {
        let (id, gid) = (s(c, "id"), s(c, "group"));
        if self.is_cart(&self.list_of(c)) {
            return None;
        }
        let mode = self.cue(gid).map(|g| s(g, "mode")).unwrap_or("");
        if matches!(mode, "all" | "random" | "playlist") {
            return None;
        }
        // eine Gruppe „der Reihe nach“ setzt sich mit ihrem ersten Cue fort
        if s(c, "type") == "group" && s(c, "mode") == "first" && !self.children(id).is_empty() {
            return None;
        }
        let list = self.list_of(c);
        let i = self.index(id)?;
        let mut rest = self.cues()[i + 1..].iter().filter_map(Value::as_object);
        if let Some(n) = rest.find(|n| s(n, "group") == gid && (!gid.is_empty() || self.list_of(n) == list)) {
            return Some(s(n, "id").to_string());
        }
        if mode == "first" { self.after_group(self.cue(gid)?) } else { None }
    }
    /// hinter einer „der Reihe nach“-Gruppe weiter
    fn after_group(&self, g: &Cue) -> Option<String> {
        let (id, up) = (s(g, "id"), s(g, "group"));
        let i = self.index(id)?;
        let list = self.list_of(g);
        let mut rest = self.cues()[i + 1..].iter().filter_map(Value::as_object);
        if let Some(n) = rest.find(|n| s(n, "group") == up && self.list_of(n) == list) {
            return Some(s(n, "id").to_string());
        }
        self.cue(up).filter(|u| s(u, "mode") == "first").and_then(|u| self.after_group(u))
    }
    pub(super) fn armed(&self, c: &Cue) -> bool {
        self.arm.get(s(c, "id")).copied().unwrap_or(b(c, "armed"))
    }
    /// unscharf und „ganz übergehen“
    fn skipped(&self, c: &Cue) -> bool {
        b(c, "skip") && !self.armed(c)
    }
    /// Ziel eines Cues; ein Ziel-Cue kann es für diesen Lauf umgestellt haben
    pub(super) fn target<'a>(&'a self, c: &'a Cue) -> &'a str {
        self.retarget.get(s(c, "id")).map(String::as_str).unwrap_or(s(c, "target"))
    }

    // ------------------------------------------------------------ Auslösen
    pub fn go(&mut self, now: f64) {
        let Some(c) = self.cue(&self.playhead).cloned() else { return };
        self.fire(s(&c, "id"), true, now);
        if s(&c, "type") == "goto" && self.armed(&c) {
            return;
        }
        let mut last = c;
        while s(&last, "type") == "group" && s(&last, "mode") == "first" {
            match self.children(s(&last, "id")).into_iter().next() {
                Some(k) => last = k,
                None => break,
            }
        }
        let mut nx = self.next_after(s(&last, "id"));
        // Kette aus „weiter“/„folgt“ überspringen, ebenso übergangene Cues
        while let Some(c) = nx.as_deref().and_then(|n| self.cue(n)).cloned() {
            let skip = self.skipped(&c);
            if s(&last, "cont") == "none" && !skip {
                break;
            }
            nx = self.next_after(s(&c, "id"));
            if !skip {
                last = c;
            }
        }
        self.playhead = nx.unwrap_or_default();
        self.state_dirty = true;
    }

    /// GO in einer anderen Liste, ohne sie anzuzeigen
    pub(super) fn go_in(&mut self, list: &str, now: f64) {
        let back = self.cur.clone();
        self.show_list(list);
        self.go(now);
        self.show_list(&back);
    }

    /// andere Liste anzeigen; jede behält ihren Zeiger
    pub(super) fn show_list(&mut self, list: &str) {
        if list == self.cur || !(list.is_empty() || self.doc["lists"].as_array().is_some_and(|a| a.iter().any(|l| l["id"] == list))) {
            return;
        }
        let old = std::mem::replace(&mut self.cur, list.to_string());
        self.heads.insert(old, std::mem::take(&mut self.playhead));
        self.playhead = match self.heads.remove(list) {
            Some(h) if h.is_empty() || self.cue(&h).is_some_and(|c| self.list_of(c) == list) => h,
            _ => self.first_id(),
        };
        self.state_dirty = true;
    }

    pub fn fire(&mut self, id: &str, chain: bool, now: f64) {
        let Some(c) = self.cue(id) else { return };
        if self.is_active(id) {
            let second = s(c, "second").to_string();
            if !second.is_empty() && self.is_held(id) {
                return self.set_hold(id, Some(false), now);
            }
            match second.as_str() {
                "none" => return,
                "stop" => return self.stop(id, 0.3, now),
                "hardstop" => return self.stop(id, 0.02, now),
                "panic" => return self.stop(id, self.panic_time(), now),
                "devamp" => {
                    self.devamp(id, false, now);
                    return;
                }
                "next" => return self.skip_track(id, 1, now),
                "prev" => return self.skip_track(id, -1, now),
                _ => {}
            }
        }
        let off = match self.loaded.remove(id) {
            Some(at) => self.entry(id, at),
            None => 0.0,
        };
        self.fire_with(id, chain, now, off, None);
    }

    /// Einstieg in Sekunden ab dem Auslösen; `at` zählt ab Beginn der Wirkung, negativ vom Ende
    pub(super) fn entry(&self, id: &str, at: f64) -> f64 {
        let Some(c) = self.cue(id) else { return 0.0 };
        if at == 0.0 {
            return 0.0;
        }
        let at = if at < 0.0 { self.length(c).map(|l| (l + at).max(0.0)).unwrap_or(0.0) } else { at };
        f(c, "pre") + at
    }

    /// Auslösen, als wäre es schon `off` Sekunden her
    pub(super) fn fire_with(&mut self, id: &str, chain: bool, now: f64, off: f64, fade_in: Option<f64>) {
        let Some(mut c) = self.cue(id).cloned() else { return };
        while self.skipped(&c) {
            if !chain {
                return;
            }
            let Some(n) = self.chain_next(&c).and_then(|n| self.cue(&n)).cloned() else { return };
            c = n;
        }
        let id = s(&c, "id").to_string();
        if self.is_active(&id) {
            // erneut auslösen = neu starten
            self.stop(&id, 0.05, now);
        }
        let pre = f(&c, "pre");
        let mut a = self.new_active(c, chain, now);
        a.state = if pre > off { "pre" } else { "run" };
        a.t0 = now - off;
        a.pre = pre;
        a.due = Some(now + (pre - off).max(0.0));
        a.off = (off - pre).max(0.0);
        a.fade_in = fade_in;
        self.active.push(a);
        self.state_dirty = true;
    }

    pub(super) fn new_active(&mut self, cue: Cue, chain: bool, now: f64) -> Active {
        self.serial += 1;
        Active {
            id: s(&cue, "id").to_string(), serial: self.serial, cue, chain, state: "run", t0: now, pre: 0.0, dur: 0.0,
            started: false, due: None, hold: None, after: After::Nothing, off: 0.0, fade_in: None, player: None, scale: 1.0,
            live: false, list: None, frozen: false,
        }
    }

    // ------------------------------------------------------------ Uhrwerk
    /// Alles ausführen, was bis `now` fällig ist – in zeitlicher Reihenfolge.
    pub fn tick(&mut self, now: f64) {
        self.sweep(now);
        let (mut last, mut same) = (f64::NEG_INFINITY, 0u32);
        loop {
            // früheste fällige Aufgabe; bei Gleichstand die ältere, Aufräumen zuletzt
            let mut best: Option<(f64, u64, Task)> = None;
            let mut offer = |d: f64, rank: u64, task: Task| {
                if d <= now && best.as_ref().map(|b| (d, rank) < (b.0, b.1)).unwrap_or(true) {
                    best = Some((d, rank, task));
                }
            };
            for a in &self.active {
                if let Some(d) = a.due {
                    offer(d, a.serial, Task::Step(a.serial));
                }
                if let Some(d) = self.track_due(a) {
                    offer(d, a.serial, Task::Track(a.serial));
                }
            }
            const LATE: u64 = u64::MAX;
            for m in self.aux.iter().filter(|m| m.sent < m.steps) {
                offer(m.t0 + m.sent as f64 * m.sec / m.steps as f64, LATE - 3, Task::Master);
            }
            for r in &self.rates {
                offer(r.next, LATE - 3, Task::Rate);
            }
            for (i, p) in self.pend.iter().enumerate().filter(|(_, p)| p.hold.is_none()) {
                offer(p.at, LATE - 2, Task::Pend(i));
            }
            if let Some(t) = self.settle {
                offer(t, LATE, Task::Settle);
            }
            let Some((t, _, task)) = best else { break };
            same = if t == last { same + 1 } else { 0 };
            last = t;
            self.clock = t;
            if same > LOOP_LIMIT {
                let c = match task {
                    Task::Step(n) | Task::Track(n) => self.active.iter().find(|a| a.serial == n).map(|a| Self::title(&a.cue)),
                    _ => self.active.iter().find(|a| a.list.is_some()).map(|a| Self::title(&a.cue)),
                };
                self.active.retain(|a| a.due.is_none_or(|d| d > t) && a.list.is_none());
                self.pend.clear();
                self.settle = None;
                self.state_dirty = true;
                self.log(format!("Cue {} startet sich im Kreis – abgebrochen", c.unwrap_or_default()), "err");
                break;
            }
            match task {
                Task::Step(serial) => self.step(serial, t),
                Task::Master => self.fade_step(t),
                Task::Rate => self.rate_step(t),
                Task::Pend(i) => {
                    let p = self.pend.remove(i);
                    self.state_dirty = true;
                    self.settle = Some(t);
                    self.chain(&p.cue, t, 0.0);
                }
                Task::Track(serial) => {
                    let xf = self.active.iter().find(|a| a.serial == serial).map(|a| self.xfade(a)).unwrap_or(0.0);
                    self.next_track(serial, 1, xf, t);
                }
                Task::Settle => {
                    self.settle = None;
                    self.settle_groups(t);
                }
            }
            self.duck(t);
        }
    }

    fn fade_step(&mut self, t: f64) {
        let Some(i) = self
            .aux
            .iter()
            .position(|m| m.sent < m.steps && (m.t0 + m.sent as f64 * m.sec / m.steps as f64) == t)
        else {
            return;
        };
        let m = &mut self.aux[i];
        m.sent += 1;
        let v = m.from + (m.to - m.from) * m.sent as f64 / m.steps as f64;
        let v = (v * 100.0).round() / 100.0;
        if m.sent >= m.steps {
            self.aux.remove(i);
        }
        self.master = v;
        self.eng("/master/gain", vec![Val::F(v)]);
    }

    /// Tempo-Blenden, 20 Schritte je Sekunde
    fn rate_step(&mut self, t: f64) {
        let Some(i) = self.rates.iter().position(|r| r.next == t) else { return };
        let r = &mut self.rates[i];
        r.next += 0.05;
        let k = if r.sec <= 0.0 { 1.0 } else { ((t - r.t0) / r.sec).min(1.0) };
        // gleichmäßig in Tonhöhe, nicht im Faktor
        let v = r.from * (r.to / r.from).powf(k);
        let id = r.id.clone();
        if k >= 1.0 {
            self.rates.remove(i);
        }
        let Some(a) = self.active.iter_mut().find(|a| a.id == id && a.hold.is_none()) else {
            return self.rates.retain(|r| r.id != id);
        };
        let Some(p) = &mut a.player else { return };
        p.set_rate(v, t);
        a.due = Some(p.due());
        a.dur = p.remaining(t).map(|r| t - a.t0 + r).unwrap_or(-1.0);
        self.eng("/cue/rate", vec![Val::S(Self::obj_of(&id)), Val::F(v)]);
        self.state_dirty = true;
    }

    fn step(&mut self, serial: u64, t: f64) {
        let Some(i) = self.active.iter().position(|a| a.serial == serial) else { return };
        if self.active[i].started {
            return if self.active[i].player.is_some() { self.play_step(i, t) } else { self.finish(serial, t, true, 0.0) };
        }
        let (c, chain, off) = (self.active[i].cue.clone(), self.active[i].chain, self.active[i].off);
        {
            let a = &mut self.active[i];
            a.started = true;
            a.state = "run";
            a.t0 = t - off;
            a.due = None;
        }
        self.state_dirty = true;
        let armed = self.armed(&c);
        if armed {
            if s(&c, "type") != "goto" {
                self.journal.push(format!("Cue {}", Self::title(&c)));
            }
            if !self.ran.iter().any(|r| r == s(&c, "id")) {
                self.ran.push(s(&c, "id").to_string());
            }
            self.stop_others(&c, t);
        }
        let res = if armed { self.action(&c, serial, t, off) } else { Ok((Run::For(0.0), After::Nothing)) };
        let (run, after) = match res {
            Ok(r) => r,
            Err(e) => {
                // ein kaputter Cue darf die Show nicht anhalten
                self.log(format!("Cue {} „{}“: {}", s(&c, "number"), s(&c, "name"), e), "err");
                return self.finish(serial, t, false, 0.0);
            }
        };
        let est = if matches!(run, Run::Group) { self.length(&c).unwrap_or(-1.0) } else { 0.0 };
        let (mut done, mut over) = (false, 0.0);
        if let Some(a) = self.active.iter_mut().find(|a| a.serial == serial) {
            a.after = after;
            match run {
                Run::For(d) => {
                    a.dur = d;
                    if d - off > 0.0 {
                        a.due = Some(t + d - off);
                    } else {
                        done = true;
                        over = off - d;
                    }
                }
                Run::Open => a.dur = -1.0,
                Run::Group => {
                    a.dur = est;
                    a.live = true;
                    self.settle = Some(t);
                }
                Run::File => {
                    a.due = a.player.as_ref().map(Player::due);
                    a.dur = a.player.as_ref().and_then(|p| p.remaining(t)).map(|r| off + r).unwrap_or(-1.0);
                }
            }
        }
        if chain && s(&c, "cont") == "continue" {
            self.chain_later(&c, t, off);
        }
        if done {
            self.finish(serial, t, true, over);
        }
    }

    /// Cue ist zu Ende: Nacharbeit, aus der Liste der laufenden nehmen, „folgt danach“ auslösen.
    /// Wurde der Cue inzwischen angehalten, passiert nichts mehr. `over`: so lange ist das Ende schon her.
    pub(super) fn finish(&mut self, serial: u64, t: f64, run_after: bool, over: f64) {
        let Some(i) = self.active.iter().position(|a| a.serial == serial) else { return };
        if run_after {
            let after = std::mem::replace(&mut self.active[i].after, After::Nothing);
            match after {
                After::Nothing => {}
                After::Remove(obj) => self.eng(format!("/obj/{obj}/remove"), vec![Val::F(0.2)]),
                After::FadeDone { stop, target, obj, own_obj } => {
                    if stop {
                        let group = self.cue(&target).is_some_and(|c| s(c, "type") == "group");
                        if !target.is_empty() && (group || self.is_active(&target)) {
                            self.stop(&target, 0.2, t);
                        } else if own_obj {
                            self.eng(format!("/obj/{obj}/remove"), vec![Val::F(0.2)]);
                        }
                    }
                }
            }
        }
        let Some(i) = self.active.iter().position(|a| a.serial == serial) else { return };
        let a = self.active.remove(i);
        self.drop_pic(&a, 0.0, t);
        self.rates.retain(|r| r.id != a.id);
        self.settle = Some(t);
        self.state_dirty = true;
        if a.chain && s(&a.cue, "cont") == "follow" {
            self.chain_later(&a.cue, t, over);
        }
    }

    /// Nachfolger starten, wenn der Nachlauf um ist; `over`: so viel davon ist schon vorbei
    pub(super) fn chain_later(&mut self, c: &Cue, t: f64, over: f64) {
        let post = x(c, "post");
        if post > over {
            self.pend.push(Pending { at: t + post - over, from: t - over, cue: c.clone(), hold: None });
        } else {
            self.chain(c, t, over - post);
        }
    }

    pub(super) fn chain(&mut self, c: &Cue, t: f64, off: f64) {
        if let Some(n) = self.chain_next(c) {
            self.fire_with(&n, true, t, off, None);
        }
    }

    // ------------------------------------------------------------ Gruppen und Playlists
    fn settle_groups(&mut self, t: f64) {
        let empty: Vec<(u64, bool)> = self
            .active
            .iter()
            .filter(|g| g.live && g.hold.is_none())
            .filter(|g| !self.active.iter().any(|a| a.id != g.id && self.inside(&a.id, &g.id)))
            .filter(|g| !self.pend.iter().any(|p| self.inside(s(&p.cue, "id"), &g.id)))
            .map(|g| (g.serial, g.list.is_some()))
            .collect();
        for (serial, list) in empty {
            if !list || !self.next_track(serial, 1, 0.0, t) {
                self.finish(serial, t, true, 0.0);
            }
        }
    }

    /// Überblendzeit in den nächsten Titel: höchstens die halbe Länge des laufenden
    fn xfade(&self, a: &Active) -> f64 {
        let len = a.list.as_ref().and_then(|l| l.order.get(l.k)).and_then(|id| self.active.iter().find(|k| k.id == *id)).map(|k| k.dur);
        x(&a.cue, "xfade").min(len.filter(|d| *d > 0.0).unwrap_or(f64::MAX) / 2.0).max(0.0)
    }

    fn track_due(&self, a: &Active) -> Option<f64> {
        let l = a.list.as_ref().filter(|_| a.hold.is_none() && x(&a.cue, "xfade") > 0.0)?;
        if l.k + 1 >= l.order.len() && !b(&a.cue, "loop") {
            return None;
        }
        let k = self.active.iter().find(|k| k.id == l.order[l.k] && k.started && k.hold.is_none())?;
        let end = match &k.player {
            Some(p) => p.end()?,
            None => k.due?,
        };
        Some(end - self.xfade(a))
    }

    /// Titel wechseln; false, wenn die Playlist zu Ende ist
    fn next_track(&mut self, serial: u64, step: i64, fade: f64, t: f64) -> bool {
        let Some(i) = self.active.iter().position(|a| a.serial == serial) else { return false };
        let (again, mix) = (b(&self.active[i].cue, "loop"), b(&self.active[i].cue, "shuffle"));
        let Some(l) = &self.active[i].list else { return false };
        let (mut order, n) = (l.order.clone(), l.order.len() as i64);
        let old = order.get(l.k).cloned().unwrap_or_default();
        let mut k = l.k as i64 + step;
        if k >= n {
            if !again || n == 0 {
                return false;
            }
            if mix {
                self.shuffle(&mut order);
                if n > 1 && order[0] == old {
                    order.swap(0, 1);
                }
            }
            k = 0;
        }
        let k = k.max(0) as usize;
        let new = order[k].clone();
        self.active[i].list = Some(Playlist { order, k });
        self.stop(&old, if fade > 0.0 { fade } else { 0.05 }, t);
        self.fire_with(&new, false, t, 0.0, (fade > 0.0).then_some(fade));
        self.state_dirty = true;
        true
    }

    /// in einer laufenden Playlist vor oder zurück
    pub(super) fn skip_track(&mut self, id: &str, step: i64, now: f64) {
        let Some(a) = self.active.iter().find(|a| a.id == id && a.list.is_some()) else { return };
        let (serial, fade) = (a.serial, self.xfade(a).min(2.0));
        if !self.next_track(serial, step, fade, now) {
            self.stop(id, 0.3, now);
        }
    }

    fn random(&mut self, n: usize) -> usize {
        self.rng ^= self.rng << 13;
        self.rng ^= self.rng >> 7;
        self.rng ^= self.rng << 17;
        ((self.rng >> 16) % n.max(1) as u64) as usize
    }

    fn shuffle(&mut self, v: &mut [String]) {
        for i in (1..v.len()).rev() {
            let j = self.random(i + 1);
            v.swap(i, j);
        }
    }

    /// Kinder starten – je nach Art der Gruppe
    fn group(&mut self, c: &Cue, serial: u64, t: f64, off: f64) -> Run {
        let id = s(c, "id").to_string();
        let kids: Vec<String> = self.children(&id).iter().map(|k| s(k, "id").to_string()).collect();
        match s(c, "mode") {
            "first" => {
                if let Some(k) = kids.first() {
                    self.fire_with(k, true, t, off, None);
                }
                return Run::For(0.0);
            }
            "one" => {
                if let Some(k) = kids.first() {
                    self.fire_with(k, true, t, off, None);
                }
            }
            "random" => {
                let ready: Vec<String> = kids.into_iter().filter(|k| self.cue(k).is_some_and(|k| self.armed(k))).collect();
                let mut seen = self.drawn.remove(&id).unwrap_or_default();
                let mut left: Vec<String> = ready.iter().filter(|k| !seen.contains(k)).cloned().collect();
                if left.is_empty() {
                    // Runde ist um: alle wieder im Topf, nur nicht zweimal derselbe hintereinander
                    let last = seen.pop().unwrap_or_default();
                    left = ready.iter().filter(|k| **k != last || ready.len() == 1).cloned().collect();
                    seen.clear();
                }
                if !left.is_empty() {
                    let k = left[self.random(left.len())].clone();
                    seen.push(k.clone());
                    self.fire_with(&k, false, t, off, None);
                }
                self.drawn.insert(id, seen);
            }
            "playlist" => {
                let mut order: Vec<String> = kids.into_iter().filter(|k| self.cue(k).is_some_and(|k| self.armed(k))).collect();
                if b(c, "shuffle") {
                    self.shuffle(&mut order);
                }
                let (mut k, mut off) = (0, off);
                while k + 1 < order.len() {
                    let xf = x(c, "xfade");
                    let Some(len) = self.cue(&order[k]).and_then(|k| Some(f(k, "pre") + self.length(k)?)) else { break };
                    let len = len - xf.min(len / 2.0);
                    if off < len {
                        break;
                    }
                    off -= len;
                    k += 1;
                }
                if let Some(first) = order.get(k).cloned() {
                    self.fire_with(&first, false, t, off, None);
                    if let Some(a) = self.active.iter_mut().find(|a| a.serial == serial) {
                        a.list = Some(Playlist { order, k });
                    }
                }
            }
            _ => {
                for k in &kids {
                    self.fire_with(k, false, t, off, None);
                }
            }
        }
        Run::Group
    }

    /// Länge ohne Vorlauf; None = offen oder nicht vorhersagbar
    pub(super) fn length(&self, c: &Cue) -> Option<f64> {
        if !self.armed(c) {
            return Some(0.0);
        }
        match s(c, "type") {
            "wait" | "fade" => Some(f(c, "time")),
            "scene" => Some(f(c, "fade")),
            "video" if !self.plays(c) => Some(f(c, "dur")).filter(|d| *d > 0.0),
            "video" if b(c, "hold") => None,
            "audio" | "video" if s(c, "src").starts_with("file:") => match self.file_player(c, 0.0, 0.0) {
                Ok((Some(p), _, _)) => p.remaining(0.0),
                _ => Some(0.0),
            },
            "audio" => match self.sound(s(c, "src")) {
                Ok((mode, d)) if mode == "oneshot" => d,
                Ok(_) => None,
                Err(_) => Some(0.0),
            },
            "group" => {
                let kids = self.children(s(c, "id"));
                let full = |k: &Cue| Some(f(k, "pre") + self.length(k)?);
                match s(c, "mode") {
                    "random" => None,
                    "playlist" if b(c, "loop") => None,
                    "playlist" => {
                        let l = kids.iter().filter(|k| self.armed(k)).map(full).collect::<Option<Vec<f64>>>()?;
                        let n = l.len();
                        Some(l.iter().enumerate().map(|(i, d)| if i + 1 < n { d - x(c, "xfade").min(d / 2.0) } else { *d }).sum())
                    }
                    "all" => kids.iter().map(full).collect::<Option<Vec<f64>>>().map(|v| v.into_iter().fold(0.0, f64::max)),
                    _ => {
                        let (mut t, mut end) = (0.0, 0.0f64);
                        for k in &kids {
                            let run = t + f(k, "pre");
                            let stop = run + self.length(k)?;
                            end = end.max(stop);
                            match s(k, "cont") {
                                "continue" => t = run + x(k, "post"),
                                "follow" => t = stop + x(k, "post"),
                                _ => break,
                            }
                        }
                        Some(end)
                    }
                }
            }
            _ => Some(0.0),
        }
    }

    // ------------------------------------------------------------ andere Cues beeinflussen
    /// „andere ausblenden“ beim Start
    fn stop_others(&mut self, c: &Cue, t: f64) {
        let (id, scope, list) = (s(c, "id"), s(c, "over"), self.list_of(c));
        if scope.is_empty() {
            return;
        }
        let hit: Vec<String> = self
            .active
            .iter()
            .filter(|a| a.id != id && !self.inside(id, &a.id) && !self.inside(&a.id, id))
            .filter(|a| match scope {
                "all" => true,
                "list" => self.list_of(&a.cue) == list,
                _ => s(&a.cue, "group") == s(c, "group") && self.list_of(&a.cue) == list,
            })
            .map(|a| a.id.clone())
            .collect();
        for k in hit {
            self.stop(&k, x(c, "overTime"), t);
        }
    }

    /// Absenkung aller laufenden Klänge neu bestimmen und melden, was sich geändert hat
    pub(super) fn duck(&mut self, t: f64) {
        let on = |a: &&Active| a.started && a.hold.is_none();
        let by: Vec<(String, String, f64, f64)> = self
            .active
            .iter()
            .filter(on)
            .filter(|a| x(&a.cue, "duck") != 0.0)
            .map(|a| (a.id.clone(), self.list_of(&a.cue), x(&a.cue, "duck"), x(&a.cue, "duckTime")))
            .collect();
        if by.is_empty() && self.ducked.is_empty() {
            return;
        }
        if let Some(b) = by.last() {
            self.duck_sec = b.3;
        }
        let mut now: HashMap<String, f64> = HashMap::new();
        let mut say = Vec::new();
        for a in self.active.iter().filter(|a| a.started && !a.frozen && self.sounds(&a.cue)) {
            let list = self.list_of(&a.cue);
            let db: f64 = by
                .iter()
                .filter(|d| d.0 != a.id && d.1 == list && !self.inside(&a.id, &d.0) && !self.inside(&d.0, &a.id))
                .map(|d| d.2)
                .sum();
            let old = self.ducked.get(&a.id).copied();
            if old.unwrap_or(0.0) != db {
                // gerade erst gestartet: gleich leise beginnen
                let sec = if a.t0 + a.off >= t { 0.0 } else { self.duck_sec };
                say.push((Self::obj_of(&a.id), db, sec));
            }
            if db != 0.0 {
                now.insert(a.id.clone(), db);
            }
        }
        self.ducked = now;
        for (obj, db, sec) in say {
            self.eng(format!("/obj/{obj}/duck"), vec![Val::F(db), Val::F(sec)]);
        }
    }

    /// Schleife im Ziel beenden
    pub(super) fn devamp(&mut self, id: &str, whole: bool, t: f64) -> bool {
        let Some(a) = self.active.iter_mut().find(|a| a.id == id && a.started) else { return false };
        let Some(p) = &mut a.player else { return false };
        // in der Pause steht die Uhr der Abspielstelle
        let at = a.hold.map(|h| h.0).unwrap_or(t);
        if !p.devamp(whole, at) {
            return false;
        }
        a.dur = p.remaining(at).map(|r| at - a.t0 + r).unwrap_or(-1.0);
        if a.hold.is_none() {
            a.due = Some(p.due());
        }
        self.state_dirty = true;
        true
    }

    pub fn stop(&mut self, id: &str, fade: f64, now: f64) {
        let was = self.active.iter().position(|a| a.id == id).map(|i| self.active.remove(i));
        self.aux.retain(|m| m.cue != id);
        self.rates.retain(|r| r.id != id);
        self.hand.retain(|h| h.target != id);
        self.pend.retain(|p| s(&p.cue, "id") != id);
        if let Some(a) = &was {
            self.drop_pic(a, fade, now);
        }
        let Some(c) = self.cue(id).cloned().or(was.as_ref().map(|a| a.cue.clone())) else { return };
        match (s(&c, "type"), was.is_some()) {
            (_, true) if was.as_ref().is_some_and(|a| a.started && !a.frozen && s(&a.cue, "type") == "video" && self.sounds(&a.cue)) => {
                self.eng(format!("/obj/{}/remove", Self::obj_of(id)), vec![Val::F(fade.max(0.02))])
            }
            ("audio", true) => self.eng(format!("/obj/{}/remove", Self::obj_of(id)), vec![Val::F(fade.max(0.02))]),
            ("seq", true) => self.eng("/seq/stop", vec![Val::S(s(&c, "seq").into())]),
            ("group", _) => {
                for k in self.children(id) {
                    self.stop(s(&k, "id"), fade, now);
                }
            }
            _ => {}
        }
        self.settle = Some(self.settle.map_or(now, |t| t.min(now)));
        self.state_dirty = true;
    }

    /// Pause ein/aus. Ohne `id`: alles, was läuft, anhalten – ist schon alles in Pause, alles weiterlaufen lassen.
    /// Angehalten werden Klänge, Wartezeiten und Vorläufe; begonnene Blenden und Szenenwechsel laufen zu Ende.
    pub fn pause(&mut self, id: &str, now: f64) {
        self.set_hold(id, None, now);
    }

    /// `want`: anhalten, weiterlaufen lassen oder (None) umschalten
    pub(super) fn set_hold(&mut self, id: &str, want: Option<bool>, now: f64) {
        let can = |a: &Active| a.state == "pre" || !matches!(s(&a.cue, "type"), "fade" | "scene");
        let mine = |k: &str| id.is_empty() || k == id || self.inside(k, id);
        let hit: Vec<u64> = self.active.iter().filter(|a| mine(&a.id) && can(a)).map(|a| a.serial).collect();
        let wait: Vec<usize> = (0..self.pend.len()).filter(|i| mine(s(&self.pend[*i].cue, "id"))).collect();
        if hit.is_empty() && wait.is_empty() {
            return;
        }
        let hold = want.unwrap_or_else(|| {
            self.active.iter().any(|a| hit.contains(&a.serial) && a.hold.is_none())
                || wait.iter().any(|i| self.pend[*i].hold.is_none())
        });
        for i in wait {
            let p = &mut self.pend[i];
            match p.hold {
                None if hold => p.hold = Some(now),
                Some(since) if !hold => {
                    p.hold = None;
                    p.at += now - since;
                    p.from += now - since;
                }
                _ => {}
            }
        }
        let mut objs = Vec::new();
        let loud: Vec<u64> = self.active.iter().filter(|a| a.started && !a.frozen && self.sounds(&a.cue)).map(|a| a.serial).collect();
        for a in self.active.iter_mut().filter(|a| hit.contains(&a.serial) && a.hold.is_some() != hold) {
            if hold {
                a.hold = Some((now, a.due.map(|d| d - now)));
                a.due = None;
            } else if let Some((since, rest)) = a.hold.take() {
                a.t0 += now - since;
                a.due = rest.map(|r| now + r);
                if let Some(p) = &mut a.player {
                    // die Quelle steht erst, wenn sie ausgeblendet ist
                    let fade = if loud.contains(&a.serial) { HOLD_FADE } else { 0.0 };
                    p.shift((now - since - fade).max(0.0));
                    a.due = (!a.frozen).then(|| p.due());
                }
            }
            if loud.contains(&a.serial) {
                objs.push(Self::obj_of(&a.id));
            }
        }
        for o in objs {
            self.eng(format!("/obj/{o}/pause"), vec![Val::I(hold as i64)]);
        }
        let what = if id.is_empty() { "alles".into() } else { self.cue(id).map(Self::title).unwrap_or_default() };
        self.journal.push(format!("{} {what}", if hold { "Pause" } else { "Weiter" }));
        self.settle = Some(now);
        self.state_dirty = true;
    }

    /// Alle Cues anhalten; die Soundscape-Szene bleibt stehen.
    pub fn stop_all(&mut self, fade: Option<f64>, now: f64) {
        let fade = fade.unwrap_or_else(|| self.panic_time());
        self.pend.clear();
        for id in self.active_ids() {
            self.stop(&id, fade, now);
        }
    }

    /// Alles aus: Cues, Abläufe und Szene ausblenden – die Mikroports bleiben offen.
    pub fn panic(&mut self, fade: Option<f64>, now: f64) {
        let fade = fade.unwrap_or_else(|| self.panic_time());
        self.stop_all(Some(fade), now);
        self.eng("/seq/stop", vec![]);
        self.eng("/panic", vec![Val::F(fade), Val::I(1)]);
    }

    // ------------------------------------------------------------ Wirkung
    pub(super) fn obj_of(id: &str) -> String {
        format!("cue_{id}")
    }

    /// (Modus, Dauer in s) eines Klangs aus der Bibliothek.
    pub(super) fn sound(&self, src: &str) -> Result<(String, Option<f64>), String> {
        let Some(sid) = src.strip_prefix("lib:") else { return Ok(("synth".into(), None)) };
        match self.library.get(sid) {
            Some((m, d)) => Ok((m.clone(), Some(*d))),
            None => Err(format!("Klang „{sid}“ fehlt in der Bibliothek")),
        }
    }

    /// Worauf eine Blende wirkt: ein Objekt, ein Audio-Cue oder alle laufenden Klänge einer Gruppe
    pub(super) fn target_objs(&self, c: &Cue) -> Vec<String> {
        if !s(c, "obj").is_empty() {
            return vec![s(c, "obj").to_string()];
        }
        let id = self.target(c);
        match self.cue(id).map(|t| s(t, "type")) {
            Some("audio") => vec![Self::obj_of(id)],
            Some("video") if self.active.iter().any(|a| a.id == id && a.started && !a.frozen && self.sounds(&a.cue)) => vec![Self::obj_of(id)],
            Some("group") => self
                .active
                .iter()
                .filter(|a| a.started && !a.frozen && self.sounds(&a.cue) && self.inside(&a.id, id))
                .map(|a| Self::obj_of(&a.id))
                .collect(),
            _ => vec![],
        }
    }

    pub(super) fn patch(&self, pid: &str) -> Result<(String, u16, String), String> {
        let p = self.doc["settings"]["patches"]
            .as_array()
            .and_then(|a| a.iter().find(|p| p["id"].as_str() == Some(pid)))
            .ok_or_else(|| {
                format!("Ziel „{}“ ist nicht eingerichtet (Show → Einstellungen → Ziele)",
                        if pid.is_empty() { "–" } else { pid })
            })?;
        Ok((
            p["host"].as_str().unwrap_or("127.0.0.1").to_string(),
            p["port"].as_i64().unwrap_or(8000) as u16,
            p["prefix"].as_str().unwrap_or("").to_string(),
        ))
    }

    /// Führt den Cue aus. `off`: so lange läuft er gedanklich schon (Laden auf Zeit).
    fn action(&mut self, c: &Cue, serial: u64, t: f64, off: f64) -> Result<(Run, After), String> {
        let id = s(c, "id").to_string();
        let none = Ok((Run::For(0.0), After::Nothing));
        let kind = s(c, "type");
        let tgt = self.target(c).to_string();
        match kind {
            "video" if !self.plays(c) => {
                if s(c, "src").is_empty() {
                    return Err("kein Bild gewählt".into());
                }
                if let Some(n) = s(c, "src").strip_prefix("file:").filter(|n| !self.kinds.contains_key(*n)) {
                    return Err(format!("Datei „{n}“ fehlt"));
                }
                let dur = f(c, "dur");
                if dur > 0.0 && off >= dur {
                    return Ok((Run::For(dur), After::Nothing));
                }
                let fade_in = self.active.iter().find(|a| a.serial == serial).and_then(|a| a.fade_in);
                self.show_pic(c, serial, fade_in, t, off);
                Ok((if dur > 0.0 { Run::For(dur) } else { Run::Open }, After::Nothing))
            }
            "audio" | "video" if s(c, "src").starts_with("file:") => {
                let a = self.active.iter().find(|a| a.serial == serial);
                let fade_in = a.and_then(|a| a.fade_in);
                let (p, src, scale) = self.file_player(c, off, t)?;
                let Some(p) = p else { return Ok((Run::For(self.length(c).unwrap_or(0.0)), After::Nothing)) };
                self.emit_play(c, &p, &src, fade_in, t);
                if let Some(a) = self.active.iter_mut().find(|a| a.serial == serial) {
                    a.player = Some(p);
                    a.scale = scale;
                }
                if kind == "video" {
                    self.show_pic(c, serial, fade_in, t, off);
                }
                Ok((Run::File, if self.sounds(c) { After::Remove(Self::obj_of(&id)) } else { After::Nothing }))
            }
            "audio" => {
                let src = s(c, "src");
                if src.is_empty() {
                    return Err("kein Klang gewählt".into());
                }
                let (mode, dur) = self.sound(src)?;
                let oneshot = mode == "oneshot";
                if oneshot && off > 0.0 {
                    return Ok((Run::For(0.0), After::Nothing)); // ein kurzer Klang, der schon vorbei wäre
                }
                let fade_in = self.active.iter().find(|a| a.serial == serial).and_then(|a| a.fade_in).unwrap_or(f(c, "fadeIn"));
                let obj = Self::obj_of(&id);
                self.eng("/cue/add", vec![
                    Val::S(obj.clone()), Val::S(src.into()), Val::F(f(c, "x")), Val::F(f(c, "y")), Val::F(f(c, "gain")),
                    Val::F(fade_in), Val::F(f(c, "width")),
                ]);
                if oneshot {
                    return Ok((Run::For(dur.unwrap_or(0.0)), After::Remove(obj)));
                }
                Ok((Run::Open, After::Nothing))
            }
            "scene" => {
                if s(c, "scene").is_empty() {
                    return Err("keine Szene gewählt".into());
                }
                let fade = f(c, "fade");
                let rest = if off > 0.0 { (fade - off).max(0.05) } else { fade };
                self.eng("/scene/load", vec![Val::S(s(c, "scene").into()), Val::F(rest)]);
                Ok((Run::For(fade), After::Nothing))
            }
            "fade" => {
                let time = f(c, "time");
                let rest = if off > 0.0 { (time - off).max(0.05) } else { time };
                if s(c, "obj") == "master" {
                    let steps = ((rest * 20.0) as i64).max(1) as u32;
                    self.aux.retain(|m| m.cue != id);
                    let to = if b(c, "rel") { self.master + f(c, "gain") } else { f(c, "gain") };
                    self.aux.push(MasterFade { cue: id, from: self.master, to, t0: t, sec: rest, steps, sent: 0 });
                    return Ok((Run::For(time), After::Nothing));
                }
                let only = s(c, "only") == "pic";
                let objs = if only { vec![] } else { self.target_objs(c) };
                let pics: Vec<String> = self
                    .active
                    .iter()
                    .filter(|a| s(c, "obj").is_empty() && s(&a.cue, "type") == "video" && (a.id == tgt || self.inside(&a.id, &tgt)))
                    .map(|a| a.id.clone())
                    .collect();
                self.fade_pics(c, &pics, rest, t);
                let video = self.cue(&tgt).is_some_and(|c| s(c, "type") == "video");
                let group = self.cue(&tgt).is_some_and(|c| s(c, "type") == "group") && s(c, "obj").is_empty();
                if objs.is_empty() && !group && !video {
                    return Err("Fade ohne Ziel".into());
                }
                for obj in &objs {
                    let mut args = vec![Val::F(f(c, "gain")), Val::F(rest)];
                    if !s(c, "curve").is_empty() {
                        args.push(Val::S(s(c, "curve").into()));
                    }
                    if !b(c, "rel") {
                        self.eng(format!("/obj/{obj}/gain"), args);
                    } else if f(c, "gain") != 0.0 {
                        self.eng(format!("/obj/{obj}/gainby"), args);
                    }
                }
                if f(c, "rate") > 0.0 {
                    let goals: Vec<(String, f64)> = self
                        .active
                        .iter()
                        .filter(|a| objs.contains(&Self::obj_of(&a.id)))
                        .filter_map(|a| Some((a.id.clone(), a.player.as_ref()?.rate)))
                        .collect();
                    for (k, from) in goals {
                        self.rates.retain(|r| r.id != k);
                        self.rates.push(RateFade { id: k, from, to: f(c, "rate").clamp(0.03, 33.0), t0: t, sec: rest, next: t });
                    }
                }
                Ok((Run::For(time), After::FadeDone {
                    stop: b(c, "stop"),
                    target: if s(c, "obj").is_empty() { tgt } else { s(c, "target").into() },
                    obj: objs.into_iter().next().unwrap_or_default(),
                    own_obj: !s(c, "obj").is_empty(),
                }))
            }
            "wait" => Ok((Run::For(f(c, "time")), After::Nothing)),
            "group" => Ok((self.group(c, serial, t, off), After::Nothing)),
            // beim Einstieg mitten in eine Folge gilt alles Folgende als schon geschehen
            _ if off > 0.0 => none,
            "stop" => {
                let time = f(c, "time");
                if !tgt.is_empty() {
                    self.stop(&tgt, time, t);
                } else {
                    self.pend.retain(|p| s(&p.cue, "id") == id);
                    for k in self.active_ids() {
                        if k != id && !self.inside(&id, &k) {
                            self.stop(&k, time, t);
                        }
                    }
                }
                none
            }
            "pause" => {
                self.set_hold(&tgt, Some(true), t);
                none
            }
            "load" => {
                self.load(&tgt, f(c, "at"), t);
                none
            }
            "reset" => {
                self.reset(&tgt, t);
                none
            }
            "arm" | "disarm" => {
                if self.cue(&tgt).is_some() {
                    self.arm.insert(tgt, kind == "arm");
                }
                none
            }
            "target" => {
                if self.cue(s(c, "to")).is_none() {
                    return Err("neues Ziel gibt es nicht".into());
                }
                self.retarget.insert(tgt, s(c, "to").to_string());
                none
            }
            "devamp" => {
                let runs = self.active.iter().any(|a| a.id == tgt && a.player.is_some());
                if !runs {
                    // nichts zu verlassen: der nächste Cue soll trotzdem kommen
                    if b(c, "next") {
                        self.chain(c, t, 0.0);
                    }
                    self.log("Devamp: das Ziel läuft gerade nicht", "warn");
                    return none;
                }
                if b(c, "halt") {
                    if let Some(a) = self.active.iter_mut().find(|a| a.id == tgt) {
                        let at = a.hold.map(|h| h.0).unwrap_or(t);
                        let p = a.player.as_mut().unwrap();
                        p.stop_after_seg(at);
                        a.dur = p.remaining(at).map(|r| at - a.t0 + r).unwrap_or(-1.0);
                        a.due = a.hold.is_none().then(|| p.due());
                    }
                } else {
                    self.devamp(&tgt, b(c, "whole"), t);
                }
                if b(c, "next") {
                    self.hand.push(Handoff { cue: c.clone(), target: tgt });
                }
                none
            }
            "engine" => {
                if !s(c, "addr").starts_with('/') {
                    return Err("Adresse muss mit / beginnen".into());
                }
                self.eng(s(c, "addr"), parse_args(s(c, "args")));
                none
            }
            "seq" => {
                self.eng("/seq/run", vec![Val::S(s(c, "seq").into())]);
                none
            }
            // Ausgaben an fremde Geräte – im Mitlauf (Backup) unterdrückt, damit nichts doppelt ankommt
            "osc" | "ma3" | "midi" | "msc" if self.standby => none,
            "osc" => {
                if !s(c, "addr").starts_with('/') {
                    return Err("OSC-Adresse muss mit / beginnen".into());
                }
                let (host, port, _) = self.patch(s(c, "patch"))?;
                self.push(Out::Osc { host, port, addr: s(c, "addr").into(), args: parse_args(s(c, "args")) });
                none
            }
            "ma3" => {
                if s(c, "cmd").trim().is_empty() {
                    return Err("MA3-Befehl ist leer".into());
                }
                let (host, port, prefix) = self.patch(s(c, "patch"))?;
                let addr = if prefix.is_empty() { "/cmd".to_string() } else { format!("/{prefix}/cmd") };
                self.push(Out::Osc { host, port, addr, args: vec![Val::S(s(c, "cmd").into())] });
                none
            }
            "midi" => {
                let i = |k: &str| c.get(k).and_then(Value::as_i64).unwrap_or(0);
                let ch = (i("ch") - 1).clamp(0, 15) as u8;
                let (d1, d2) = ((i("d1") & 0x7F) as u8, (i("d2") & 0x7F) as u8);
                let bytes = match s(c, "kind") {
                    "note_on" => vec![0x90 | ch, d1, d2],
                    "note_off" => vec![0x80 | ch, d1, d2],
                    "cc" => vec![0xB0 | ch, d1, d2],
                    "pc" => vec![0xC0 | ch, d1],
                    k => return Err(format!("MIDI-Art unbekannt: {k}")),
                };
                self.push(Out::Midi { bytes });
                none
            }
            "msc" => {
                let dev = c.get("dev").and_then(Value::as_i64).unwrap_or(127);
                let data = msc_bytes(dev, s(c, "cmd"), s(c, "cue"), s(c, "list"))
                    .ok_or_else(|| format!("MSC-Befehl unbekannt: {}", s(c, "cmd")))?;
                let mut bytes = vec![0xF0];
                bytes.extend(data);
                bytes.push(0xF7);
                self.push(Out::Midi { bytes });
                none
            }
            "start" => {
                if self.is_held(&tgt) {
                    self.set_hold(&tgt, Some(false), t);
                } else if self.cue(&tgt).is_some() {
                    self.fire(&tgt, true, t);
                }
                none
            }
            "goto" => {
                if let Some(list) = self.cue(&tgt).map(|c| self.list_of(c)) {
                    if list == self.cur {
                        self.playhead = tgt;
                    } else {
                        self.heads.insert(list, tgt);
                    }
                }
                none
            }
            _ => none,
        }
    }

    /// Einstieg vormerken – läuft der Cue schon, springt er dorthin
    pub(super) fn load(&mut self, id: &str, at: f64, now: f64) {
        if self.cue(id).is_none() {
            return;
        }
        if self.is_active(id) {
            return self.seek(id, at, now);
        }
        self.loaded.insert(id.to_string(), at);
        self.state_dirty = true;
    }

    /// zurück auf Anfang: anhalten und alles vergessen, was dieser Lauf geändert hat. Leer = die ganze Show
    pub(super) fn reset(&mut self, id: &str, now: f64) {
        let mine: Vec<String> = self.all().map(|c| s(c, "id").to_string()).filter(|k| id.is_empty() || k == id || self.inside(k, id)).collect();
        if !id.is_empty() {
            self.stop(id, 0.3, now);
        }
        for k in mine {
            self.arm.remove(&k);
            self.retarget.remove(&k);
            self.loaded.remove(&k);
            self.drawn.remove(&k);
            self.ran.retain(|r| *r != k);
        }
        self.state_dirty = true;
    }
}
