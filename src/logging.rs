//! Structured event log: one JSON object per line, rotated at a size limit and
//! compressed with zstd, with count, total-size and age caps, so the log can
//! run for years in a few megabytes and still explain what happened.
//!
//! Layout under the log directory:
//!   lidward.jsonl                         current segment, plain JSON lines
//!   lidward-20261216T041530Z.jsonl.zst    older segments, newest name sorts last
//!   stderr.log                            launchd's stderr (panics before logging starts)
//!
//! The app keeps a log of its own in the same format (Support/AppLog.swift):
//! `app.jsonl`, and `app.1.jsonl` before it, in the user's Library/Logs/Lidward.

use jiff::tz::TimeZone;
use jiff::Timestamp;
use serde_json::{Map, Value};
use std::collections::HashMap;
use std::fmt::Write as _;
use std::fs::{self, File, OpenOptions};
use std::io::{self, BufRead, BufReader, Read, Write};
use std::os::unix::fs::OpenOptionsExt;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex, MutexGuard};
use tracing::level_filters::LevelFilter;
use tracing_subscriber::fmt::format::Writer;
use tracing_subscriber::fmt::time::FormatTime;
use tracing_subscriber::fmt::MakeWriter;
use tracing_subscriber::layer::SubscriberExt;
use tracing_subscriber::util::SubscriberInitExt;

pub const CURRENT: &str = "lidward.jsonl";
pub const APP_CURRENT: &str = "app.jsonl";
const ARCHIVE_PREFIX: &str = "lidward-";
const ARCHIVE_SUFFIX: &str = ".jsonl.zst";
const RAW_SUFFIX: &str = ".jsonl";

#[derive(Clone, Copy, Debug)]
pub struct Limits {
    /// Rotate the current segment past this size.
    pub segment_bytes: u64,
    /// Keep at most this many archived segments...
    pub keep: usize,
    /// ...taking at most this many bytes together...
    pub total_bytes: u64,
    /// ...and none older than this.
    pub max_age_days: i64,
    pub zstd_level: i32,
}

impl Default for Limits {
    fn default() -> Self {
        Limits {
            segment_bytes: 1024 * 1024,
            keep: 40,
            total_bytes: 16 * 1024 * 1024,
            max_age_days: 180,
            zstd_level: 19,
        }
    }
}

// ---------- rotating writer ----------

pub struct Rotator {
    dir: PathBuf,
    limits: Limits,
    file: Option<File>,
    size: u64,
}

fn open_append(path: &Path) -> io::Result<File> {
    OpenOptions::new()
        .create(true)
        .append(true)
        .mode(0o644)
        .custom_flags(libc::O_NOFOLLOW)
        .open(path)
}

impl Rotator {
    pub fn open(dir: &Path, limits: Limits) -> io::Result<Rotator> {
        fs::create_dir_all(dir)?;
        let mut r = Rotator {
            dir: dir.to_path_buf(),
            limits,
            file: None,
            size: 0,
        };
        r.reopen()?;
        // Finish crash recovery before rotate starts a new compression job.
        compress_leftovers(&r.dir, limits);
        if r.size >= limits.segment_bytes {
            r.rotate();
        }
        Ok(r)
    }

    fn current(&self) -> PathBuf {
        self.dir.join(CURRENT)
    }

    fn reopen(&mut self) -> io::Result<()> {
        let f = open_append(&self.current())?;
        self.size = f.metadata().map_or(0, |m| m.len());
        self.file = Some(f);
        Ok(())
    }

    /// Move the current segment aside and compress it on a background thread,
    /// so a rotation never stalls the daemon loop.
    fn rotate(&mut self) {
        self.file = None;
        // `<UTC second>-<4-digit sequence>` sorts in write order even when
        // several rotations land in the same second.
        let stamp = Timestamp::now().strftime("%Y%m%dT%H%M%SZ").to_string();
        let name = |n: u32| format!("{ARCHIVE_PREFIX}{stamp}-{n:04}{RAW_SUFFIX}");
        let mut n = 0;
        let mut raw = self.dir.join(name(n));
        while raw.exists() || raw.with_extension("jsonl.zst").exists() {
            n += 1;
            raw = self.dir.join(name(n));
        }
        if let Err(e) = fs::rename(self.current(), &raw) {
            eprintln!("lidward: log rotation failed: {e}");
        } else {
            let dir = self.dir.clone();
            let limits = self.limits;
            let source = raw.clone();
            let spawned = std::thread::Builder::new()
                .name("log-compress".into())
                .spawn(move || {
                    compress_one(&source, limits.zstd_level);
                    prune(&dir, limits);
                });
            if spawned.is_err() {
                compress_one(&raw, limits.zstd_level);
                prune(&self.dir, limits);
            }
        }
        if let Err(e) = self.reopen() {
            eprintln!("lidward: can't reopen the log: {e}");
        }
    }
}

impl Write for Rotator {
    fn write(&mut self, buf: &[u8]) -> io::Result<usize> {
        if self.size > 0 && self.size + buf.len() as u64 > self.limits.segment_bytes {
            self.rotate();
        }
        if self.file.is_none() {
            self.reopen()?;
        }
        let f = self
            .file
            .as_mut()
            .ok_or_else(|| io::Error::other("log closed"))?;
        f.write_all(buf)?;
        self.size += buf.len() as u64;
        Ok(buf.len())
    }

    fn flush(&mut self) -> io::Result<()> {
        match self.file.as_mut() {
            Some(f) => f.flush(),
            None => Ok(()),
        }
    }
}

fn compress_one(raw: &Path, level: i32) {
    let Some(name) = raw.file_name().and_then(|n| n.to_str()) else {
        return;
    };
    let base = name.trim_end_matches(RAW_SUFFIX);
    let dst = raw.with_file_name(format!("{base}{ARCHIVE_SUFFIX}"));
    let tmp = raw.with_file_name(format!(".{base}{ARCHIVE_SUFFIX}.tmp"));
    let out = match File::create_new(&tmp) {
        Ok(file) => file,
        Err(e) => {
            eprintln!("lidward: cannot start compression of {name}: {e}");
            return;
        }
    };
    let result = (|| -> io::Result<()> {
        let mut input = crate::files::open_regular(raw)?;
        let mut enc = zstd::stream::Encoder::new(out, level)?;
        enc.include_checksum(true)?;
        io::copy(&mut input, &mut enc)?;
        enc.finish()?.sync_all()?;
        fs::rename(&tmp, &dst)?;
        fs::remove_file(raw)
    })();
    if let Err(e) = result {
        let _ = fs::remove_file(&tmp);
        eprintln!("lidward: compressing {name} failed, kept it uncompressed: {e}");
    }
}

fn compress_leftovers(dir: &Path, limits: Limits) {
    if let Ok(entries) = fs::read_dir(dir) {
        for e in entries.flatten() {
            let name = e.file_name().to_string_lossy().to_string();
            if let Some(archive) = name.strip_prefix('.').and_then(|s| s.strip_suffix(".tmp")) {
                if archive.ends_with(ARCHIVE_SUFFIX) && archive_time(Path::new(archive)).is_some() {
                    let _ = fs::remove_file(e.path());
                }
            }
        }
    }
    for (path, _) in archives(dir) {
        if path.to_string_lossy().ends_with(RAW_SUFFIX) {
            compress_one(&path, limits.zstd_level);
        }
    }
    prune(dir, limits);
}

/// Archived segments, oldest first (names embed a sortable UTC stamp).
pub fn archives(dir: &Path) -> Vec<(PathBuf, u64)> {
    let mut out: Vec<(PathBuf, u64)> = fs::read_dir(dir).map_or_default(|d| {
        d.flatten()
            .filter_map(|e| {
                let path = e.path();
                archive_time(&path)?;
                let meta = e.metadata().ok()?;
                meta.is_file().then_some((path, meta.len()))
            })
            .collect()
    });
    out.sort();
    out
}

fn archive_time(path: &Path) -> Option<Timestamp> {
    let name = path.file_name()?.to_str()?;
    let stem = name
        .strip_suffix(ARCHIVE_SUFFIX)
        .or_else(|| name.strip_suffix(RAW_SUFFIX))?
        .strip_prefix(ARCHIVE_PREFIX)?;
    let stamp = match stem.split_once('-') {
        Some((stamp, n)) if n.len() >= 4 && n.bytes().all(|b| b.is_ascii_digit()) => stamp,
        Some(_) => return None,
        None => stem,
    };
    if stamp.len() != 16 {
        return None;
    }
    jiff::civil::DateTime::strptime("%Y%m%dT%H%M%SZ", stamp)
        .ok()?
        .to_zoned_datetime(TimeZone::UTC)
        .ok()
        .map(|z| z.timestamp())
}

/// Drop the oldest archives past the count, size, or age caps.
pub fn prune(dir: &Path, limits: Limits) {
    let list = archives(dir);
    let now = Timestamp::now();
    let mut total = 0u64;
    let mut kept = 0usize;
    for (path, len) in list.iter().rev() {
        let too_old = archive_time(path)
            .is_some_and(|t| now.as_second() - t.as_second() > limits.max_age_days * 86_400);
        if kept >= limits.keep || total + len > limits.total_bytes || too_old {
            let _ = fs::remove_file(path);
        } else {
            kept += 1;
            total += len;
        }
    }
}

#[derive(Clone)]
pub struct SharedRotator(Arc<Mutex<Rotator>>);

pub struct RotatorGuard<'a>(MutexGuard<'a, Rotator>);

impl Write for RotatorGuard<'_> {
    fn write(&mut self, buf: &[u8]) -> io::Result<usize> {
        self.0.write(buf)
    }
    fn flush(&mut self) -> io::Result<()> {
        self.0.flush()
    }
}

impl<'a> MakeWriter<'a> for SharedRotator {
    type Writer = RotatorGuard<'a>;
    fn make_writer(&'a self) -> Self::Writer {
        RotatorGuard(
            self.0
                .lock()
                .unwrap_or_else(std::sync::PoisonError::into_inner),
        )
    }
}

// ---------- subscriber ----------

#[derive(Clone)]
struct LocalTime(TimeZone);

impl FormatTime for LocalTime {
    fn format_time(&self, w: &mut Writer<'_>) -> std::fmt::Result {
        write!(w, "{}", local_rfc3339(Timestamp::now(), &self.0))
    }
}

pub fn local_rfc3339(t: Timestamp, tz: &TimeZone) -> String {
    t.to_zoned_datetime(tz.clone())
        .strftime("%Y-%m-%dT%H:%M:%S%.3f%:z")
        .to_string()
}

/// Send `tracing` events to the rotating JSON log (and to stderr when `echo`).
pub fn init(dir: &Path, limits: Limits, echo: bool) -> io::Result<()> {
    let writer = SharedRotator(Arc::new(Mutex::new(Rotator::open(dir, limits)?)));
    let file = tracing_subscriber::fmt::layer()
        .json()
        .flatten_event(true)
        .with_current_span(false)
        .with_span_list(false)
        .with_target(false)
        .with_timer(LocalTime(TimeZone::system()))
        .with_writer(writer);
    let stderr = echo.then(|| {
        tracing_subscriber::fmt::layer()
            .compact()
            .with_target(false)
            .with_timer(LocalTime(TimeZone::system()))
            .with_writer(io::stderr)
    });
    tracing_subscriber::registry()
        .with(LevelFilter::INFO)
        .with(file)
        .with(stderr)
        .try_init()
        .map_err(io::Error::other)
}

/// Panics go to the log with a backtrace before the process ends.
pub fn install_panic_hook() {
    std::panic::set_hook(Box::new(|info| {
        let payload = info
            .payload()
            .downcast_ref::<&str>()
            .map(ToString::to_string)
            .or_else(|| info.payload().downcast_ref::<String>().cloned())
            .unwrap_or_else(|| "unknown panic".into());
        let location = info
            .location()
            .map_or_default(|l| format!("{}:{}", l.file(), l.line()));
        let backtrace = std::backtrace::Backtrace::force_capture().to_string();
        eprintln!("lidward panic at {location}: {payload}\n{backtrace}");
        tracing::error!(event = "panic", %location, %backtrace, "panic: {payload}");
    }));
}

/// One self-contained line for short-lived processes (the guard job), written
/// with a single `O_APPEND` write so it can't interleave with the daemon's lines.
/// It never rotates; the daemon does that.
pub fn append_line(
    dir: &Path,
    level: &str,
    event: &str,
    message: &str,
    fields: Map<String, Value>,
) {
    let mut obj = Map::new();
    obj.insert(
        "timestamp".into(),
        Value::String(local_rfc3339(Timestamp::now(), &TimeZone::system())),
    );
    obj.insert("level".into(), Value::String(level.into()));
    obj.insert("message".into(), Value::String(message.into()));
    obj.insert("event".into(), Value::String(event.into()));
    obj.extend(fields);
    let mut line = Value::Object(obj).to_string();
    line.push('\n');
    let _ = fs::create_dir_all(dir);
    if let Ok(mut f) = open_append(&dir.join(CURRENT)) {
        let _ = f.write_all(line.as_bytes());
    }
}

// ---------- error throttle ----------

/// Log a repeating problem once, then at most once per window with a count of
/// what was suppressed, so a failing command can't flood the log every second.
pub struct Throttle {
    window_ms: u64,
    seen: HashMap<String, (u64, u32)>,
}

impl Throttle {
    pub fn new(window_ms: u64) -> Self {
        Throttle {
            window_ms,
            seen: HashMap::new(),
        }
    }

    /// `Some(suppressed)` when the caller should log now.
    pub fn check(&mut self, key: &str, now_ms: u64) -> Option<u32> {
        match self.seen.get_mut(key) {
            None => {
                self.seen.insert(key.to_string(), (now_ms, 0));
                Some(0)
            }
            Some((last, suppressed)) => {
                if now_ms.saturating_sub(*last) >= self.window_ms {
                    let n = *suppressed;
                    *last = now_ms;
                    *suppressed = 0;
                    Some(n)
                } else {
                    *suppressed += 1;
                    None
                }
            }
        }
    }

    /// The problem went away: the next occurrence logs immediately.
    pub fn clear(&mut self, key: &str) -> Option<u32> {
        self.seen.remove(key).map(|(_, n)| n)
    }
}

// ---------- reading ----------

#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
pub enum Level {
    Debug,
    Info,
    Warn,
    Error,
}

impl Level {
    pub fn parse(s: &str) -> Option<Level> {
        match s.to_ascii_lowercase().as_str() {
            "debug" | "trace" => Some(Level::Debug),
            "info" => Some(Level::Info),
            "warn" | "warning" => Some(Level::Warn),
            "error" => Some(Level::Error),
            _ => None,
        }
    }
}

#[derive(Clone, Debug, Default)]
pub struct Filter {
    pub since: Option<Timestamp>,
    pub min_level: Option<Level>,
    pub grep: Option<String>,
}

impl Filter {
    pub fn matches(&self, line: &str) -> bool {
        if let Some(g) = &self.grep {
            if !line.to_lowercase().contains(&g.to_lowercase()) {
                return false;
            }
        }
        if self.since.is_none() && self.min_level.is_none() {
            return true;
        }
        let Ok(Value::Object(obj)) = serde_json::from_str::<Value>(line) else {
            // Legacy plain-text lines carry no level; keep them unless filtered by time.
            return self.since.is_none() && self.min_level.is_none();
        };
        if let Some(min) = self.min_level {
            let level = obj
                .get("level")
                .and_then(Value::as_str)
                .and_then(Level::parse)
                .unwrap_or(Level::Info);
            if level < min {
                return false;
            }
        }
        if let Some(since) = self.since {
            if time(&obj).is_some_and(|t| t < since) {
                return false;
            }
        }
        true
    }
}

fn time(line: &Map<String, Value>) -> Option<Timestamp> {
    line.get("timestamp")?.as_str()?.parse().ok()
}

pub fn read_lines(path: &Path) -> io::Result<(Vec<String>, bool)> {
    let file = crate::files::open_regular(path)?;
    let reader: Box<dyn Read> = if path.to_string_lossy().ends_with(".zst") {
        Box::new(zstd::stream::Decoder::new(file)?)
    } else {
        Box::new(file)
    };
    let mut lines = Vec::new();
    let mut complete = true;
    for row in BufReader::new(reader).split(b'\n') {
        match String::from_utf8(row?) {
            Ok(line) => lines.push(line),
            Err(_) => complete = false,
        }
    }
    Ok((lines, complete))
}

/// Current segment, then newest archives first.
pub fn files_newest_first(dir: &Path) -> Vec<PathBuf> {
    let mut files = vec![dir.join(CURRENT)];
    files.extend(archives(dir).into_iter().rev().map(|(p, _)| p));
    existing(files)
}

pub fn app_files_newest_first(dir: &Path) -> Vec<PathBuf> {
    existing([APP_CURRENT, "app.1.jsonl"].map(|n| dir.join(n)).into())
}

fn existing(files: Vec<PathBuf>) -> Vec<PathBuf> {
    // A permission error needs to reach the reader, not look like an empty log.
    files
        .into_iter()
        .filter(|p| p.try_exists().unwrap_or(true))
        .collect()
}

/// The last `n` matching lines across all segments, oldest first.
pub fn tail(files_newest_first: &[PathBuf], n: usize, filter: &Filter) -> (Vec<String>, bool) {
    let mut out: Vec<String> = Vec::new();
    let mut complete = true;
    for path in files_newest_first {
        if out.len() >= n {
            break;
        }
        let lines = match read_lines(path) {
            Ok((lines, intact)) => {
                complete &= intact;
                lines
            }
            Err(e) => {
                eprintln!("lidward: can't read {}: {e}", path.display());
                complete = false;
                continue;
            }
        };
        let mut matched: Vec<String> = lines.into_iter().filter(|l| filter.matches(l)).collect();
        let need = n.saturating_sub(out.len());
        if matched.len() > need {
            matched.drain(..matched.len() - need);
        }
        matched.extend(out);
        out = matched;
    }
    (out, complete)
}

/// The last `n` lines of two logs by time. Each keeps its own order, also
/// where the clock was set back.
pub fn merge(service: Vec<String>, app: Vec<String>, n: usize) -> Vec<String> {
    let at = |line: &str| time(serde_json::from_str::<Value>(line).ok()?.as_object()?);
    let mut out = Vec::with_capacity(service.len() + app.len());
    let mut app = app.into_iter().map(|line| (at(&line), line)).peekable();
    for line in service {
        let t = at(&line);
        while let Some((_, earlier)) = app.next_if(|(u, _)| *u < t) {
            out.push(earlier);
        }
        out.push(line);
    }
    out.extend(app.map(|(_, line)| line));
    out.drain(..out.len().saturating_sub(n));
    out
}

/// `2026-12-16 13:20:01 INFO  message  key=value ...` for people.
pub fn render(line: &str) -> String {
    let Ok(Value::Object(obj)) = serde_json::from_str::<Value>(line) else {
        return line.to_string();
    };
    let ts = obj
        .get("timestamp")
        .and_then(Value::as_str)
        .map_or_default(|s| s.get(..19).unwrap_or(s).replace('T', " "));
    let level = obj.get("level").and_then(Value::as_str).unwrap_or("INFO");
    let msg = obj.get("message").and_then(Value::as_str).unwrap_or("");
    let mut out = format!("{ts} {level:<5} {msg}");
    for (k, v) in &obj {
        if matches!(k.as_str(), "timestamp" | "level" | "message" | "backtrace") {
            continue;
        }
        let v = match v {
            Value::String(s) => s.clone(),
            other => other.to_string(),
        };
        let _ = write!(out, "  {k}={v}");
    }
    if let Some(bt) = obj.get("backtrace").and_then(Value::as_str) {
        out.push('\n');
        out.push_str(bt);
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    fn small() -> Limits {
        Limits {
            segment_bytes: 200,
            keep: 3,
            total_bytes: 1_000_000,
            max_age_days: 180,
            zstd_level: 3,
        }
    }

    fn wait_for_archives(dir: &Path, n: usize) -> Vec<(PathBuf, u64)> {
        for _ in 0..200 {
            let a = archives(dir);
            if a.len() >= n && a.iter().all(|(p, _)| p.to_string_lossy().ends_with(".zst")) {
                return a;
            }
            std::thread::sleep(std::time::Duration::from_millis(10));
        }
        archives(dir)
    }

    #[test]
    fn startup_keeps_unrelated_files_and_recovers_our_interrupted_compression() {
        let dir = tempfile::tempdir().unwrap();
        for file in [
            ".notes.tmp",
            "lidward-notes.jsonl",
            "lidward-20260101T000000Z-notes.jsonl",
        ] {
            fs::write(dir.path().join(file), b"private").unwrap();
        }
        let tmp = dir
            .path()
            .join(".lidward-20261201T120000Z-0001.jsonl.zst.tmp");
        fs::write(&tmp, b"interrupted").unwrap();
        compress_leftovers(dir.path(), Limits::default());
        assert!(!tmp.exists());
        assert_eq!(archives(dir.path()), []);
        for file in [
            ".notes.tmp",
            "lidward-notes.jsonl",
            "lidward-20260101T000000Z-notes.jsonl",
        ] {
            assert_eq!(fs::read(dir.path().join(file)).unwrap(), b"private");
        }
    }

    #[test]
    fn corrupt_row_retains_the_rest_of_the_same_segment() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join(CURRENT);
        fs::write(&path, b"before\n\xff\nafter\n").unwrap();
        let (lines, complete) = tail(&[path], 10, &Filter::default());
        assert_eq!(lines, ["before", "after"]);
        assert!(!complete);
    }

    #[test]
    fn reading_a_log_does_not_follow_links() {
        let dir = tempfile::tempdir().unwrap();
        let other = dir.path().join("other");
        let log = dir.path().join(CURRENT);
        fs::write(&other, b"unrelated").unwrap();
        std::os::unix::fs::symlink(other, &log).unwrap();
        assert!(read_lines(&log).is_err());
    }

    #[test]
    fn rotates_compresses_and_reads_back_in_order() {
        let tmp = tempfile::tempdir().unwrap();
        let mut r = Rotator::open(tmp.path(), small()).unwrap();
        for i in 0..12 {
            writeln!(
                r,
                "{{\"level\":\"INFO\",\"message\":\"line {i:02} padding padding padding\"}}"
            )
            .unwrap();
        }
        let a = wait_for_archives(tmp.path(), 3);
        assert_ne!(a, []);
        assert!(a.len() <= 3, "kept {} archives", a.len());
        let files = files_newest_first(tmp.path());
        let (lines, complete) = tail(&files, 100, &Filter::default());
        assert!(complete);
        // Newest lines survive; order is preserved.
        assert!(lines.last().unwrap().contains("line 11"));
        let nums: Vec<u32> = lines
            .iter()
            .map(|l| l.split("line ").nth(1).unwrap()[..2].parse().unwrap())
            .collect();
        assert!(nums.windows(2).all(|w| w[0] < w[1]), "{nums:?}");
    }

    #[test]
    fn tail_reports_corruption_without_losing_valid_lines() {
        let tmp = tempfile::tempdir().unwrap();
        fs::write(tmp.path().join(CURRENT), "new\n").unwrap();
        fs::write(
            tmp.path().join("lidward-20261215T000000Z-0000.jsonl.zst"),
            "truncated",
        )
        .unwrap();
        fs::write(
            tmp.path().join("lidward-20261214T000000Z-0000.jsonl"),
            "old\n",
        )
        .unwrap();
        let files = files_newest_first(tmp.path());
        let filter = Filter::default();
        let (lines, complete) = tail(&files, 3, &filter);
        assert_eq!(lines, ["old", "new"]);
        assert!(!complete);
        assert!(tail(&files, 1, &filter).1);
        assert_eq!(tail(&[], 10, &filter), (vec![], true));
        assert_eq!(tail(&files[1..2], 10, &filter), (vec![], false));
    }

    #[test]
    fn merges_two_logs_by_time() {
        let line = |s: u32, zone: &str| format!(r#"{{"timestamp":"2026-12-23T{zone}","n":{s}}}"#);
        // The app may write another offset, and the service's clock went back.
        let service = vec![
            line(1, "10:00:01.000+09:00"),
            "old plain line".to_string(),
            line(3, "10:00:05.000+09:00"),
            line(4, "10:00:02.000+09:00"),
        ];
        let app = vec![line(2, "01:00:03.500Z"), line(5, "01:00:09Z")];
        let order = |n| merge(service.clone(), app.clone(), n);
        let all = [
            &service[0],
            &service[1],
            &app[0],
            &service[2],
            &service[3],
            &app[1],
        ];
        assert_eq!(order(10).iter().collect::<Vec<_>>(), all);
        assert_eq!(order(2).iter().collect::<Vec<_>>(), all[4..]);
        assert_eq!(merge(Vec::new(), app.clone(), 1), app[1..]);
    }

    #[test]
    fn total_size_cap_drops_oldest() {
        let tmp = tempfile::tempdir().unwrap();
        for i in 0..5 {
            fs::write(
                tmp.path()
                    .join(format!("lidward-2026121{i}T000000Z.jsonl.zst")),
                vec![0u8; 400],
            )
            .unwrap();
        }
        prune(
            tmp.path(),
            Limits {
                total_bytes: 1000,
                keep: 10,
                ..small()
            },
        );
        let names: Vec<String> = archives(tmp.path())
            .iter()
            .map(|(p, _)| p.file_name().unwrap().to_string_lossy().to_string())
            .collect();
        assert_eq!(
            names,
            vec![
                "lidward-20261213T000000Z.jsonl.zst",
                "lidward-20261214T000000Z.jsonl.zst"
            ]
        );
    }

    #[test]
    fn age_cap_drops_old_archives() {
        let tmp = tempfile::tempdir().unwrap();
        fs::write(tmp.path().join("lidward-20000101T000000Z.jsonl.zst"), b"x").unwrap();
        let recent = Timestamp::now().strftime("%Y%m%dT%H%M%SZ").to_string();
        fs::write(tmp.path().join(format!("lidward-{recent}.jsonl.zst")), b"x").unwrap();
        prune(tmp.path(), small());
        assert_eq!(archives(tmp.path()).len(), 1);
    }

    #[test]
    fn throttle_logs_first_then_summarizes() {
        let mut t = Throttle::new(60_000);
        assert_eq!(t.check("pmset", 0), Some(0));
        assert_eq!(t.check("pmset", 1_000), None);
        assert_eq!(t.check("pmset", 2_000), None);
        assert_eq!(t.check("pmset", 61_000), Some(2));
        assert_eq!(t.check("other", 61_000), Some(0));
        assert_eq!(t.clear("pmset"), Some(0));
        assert_eq!(t.check("pmset", 61_500), Some(0));
    }

    #[test]
    fn filters_by_level_time_and_text() {
        let old = r#"{"timestamp":"2026-12-01T10:00:00.000+09:00","level":"WARN","message":"old warning"}"#;
        let new =
            r#"{"timestamp":"2026-12-16T10:00:00.000+09:00","level":"INFO","message":"power: AC"}"#;
        let f = Filter {
            min_level: Some(Level::Warn),
            ..Filter::default()
        };
        assert!(f.matches(old) && !f.matches(new));
        let f = Filter {
            since: Some("2026-12-10T00:00:00Z".parse().unwrap()),
            ..Filter::default()
        };
        assert!(!f.matches(old) && f.matches(new));
        let f = Filter {
            grep: Some("POWER".into()),
            ..Filter::default()
        };
        assert!(f.matches(new) && !f.matches(old));
    }

    #[test]
    fn renders_json_and_passes_plain_text_through() {
        let line = r#"{"timestamp":"2026-12-16T13:20:01.123+09:00","level":"INFO","message":"holding","reason":"ac","pct":80}"#;
        assert_eq!(
            render(line),
            "2026-12-16 13:20:01 INFO  holding  pct=80  reason=ac"
        );
        assert_eq!(
            render("2026-12-08 10:49:47 legacy"),
            "2026-12-08 10:49:47 legacy"
        );
    }

    #[test]
    fn local_time_has_millis_and_offset() {
        let t: Timestamp = "2026-12-16T04:20:01.5Z".parse().unwrap();
        let s = local_rfc3339(t, &TimeZone::fixed(jiff::tz::offset(9)));
        assert_eq!(s, "2026-12-16T13:20:01.500+09:00");
    }

    #[test]
    fn append_line_writes_one_json_object() {
        let tmp = tempfile::tempdir().unwrap();
        let mut fields = Map::new();
        fields.insert("power".into(), Value::String("battery".into()));
        append_line(tmp.path(), "WARN", "guard", "released", fields);
        let (lines, complete) = read_lines(&tmp.path().join(CURRENT)).unwrap();
        assert!(complete);
        assert_eq!(lines.len(), 1);
        let v: Value = serde_json::from_str(&lines[0]).unwrap();
        assert_eq!(v["event"], "guard");
        assert_eq!(v["power"], "battery");
    }

    // ---------- properties ----------

    use proptest::prelude::*;

    proptest! {
        #[test]
        fn log_filters_never_panic(
            line in "\\{\"level\":\"\\PC{0,8}\",\"timestamp\":\"\\PC{0,30}\"\\}|\\PC{0,60}",
            level in "\\PC{0,8}",
            grep in proptest::option::of("\\PC{0,6}"),
        ) {
            let filter = Filter {
                since: Some(Timestamp::UNIX_EPOCH),
                min_level: Level::parse(&level).or(Some(Level::Warn)),
                grep,
            };
            let _ = filter.matches(&line);
        }
    }
}
