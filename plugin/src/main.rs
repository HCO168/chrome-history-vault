//! Chromium 浏览记录采集，账号、访问编号与游标兼容已有归档。
use anyhow::{ensure, Context, Result};
use chrono::{DateTime, SecondsFormat};
use rusqlite::{Connection, OpenFlags, OptionalExtension, Rows};
use serde_json::{json, Value};
use std::{
    collections::BTreeMap,
    fs,
    path::{Path, PathBuf},
};

struct Profile {
    browser: &'static str,
    dir: String,
    history: Option<PathBuf>,
}

fn roots() -> Vec<(&'static str, PathBuf)> {
    let mut roots = Vec::new();
    let base = if cfg!(windows) {
        dirs::data_local_dir()
    } else {
        dirs::config_dir()
    };
    let Some(base) = base else { return roots };
    let paths: &[(&str, &str)] = if cfg!(target_os = "macos") {
        &[
            ("chrome", "Google/Chrome"),
            ("edge", "Microsoft Edge"),
            ("brave", "BraveSoftware/Brave-Browser"),
            ("arc", "Arc/User Data"),
            ("chromium", "Chromium"),
        ]
    } else if cfg!(windows) {
        if let Ok(entries) = fs::read_dir(base.join("Packages")) {
            for e in entries.flatten().filter(|e| {
                e.file_name()
                    .to_string_lossy()
                    .starts_with("TheBrowserCompany.Arc_")
            }) {
                roots.push(("arc", e.path().join("LocalCache/Local/Arc/User Data")));
            }
        }
        &[
            ("chrome", "Google/Chrome/User Data"),
            ("edge", "Microsoft/Edge/User Data"),
            ("brave", "BraveSoftware/Brave-Browser/User Data"),
            ("chromium", "Chromium/User Data"),
        ]
    } else {
        if let Some(home) = dirs::home_dir() {
            roots.push(("chromium", home.join("snap/chromium/common/chromium")));
            for (browser, path) in [
                ("chrome", "com.google.Chrome/config/google-chrome"),
                ("chromium", "org.chromium.Chromium/config/chromium"),
                (
                    "brave",
                    "com.brave.Browser/config/BraveSoftware/Brave-Browser",
                ),
            ] {
                roots.push((browser, home.join(".var/app").join(path)));
            }
        }
        &[
            ("chrome", "google-chrome"),
            ("edge", "microsoft-edge"),
            ("brave", "BraveSoftware/Brave-Browser"),
            ("chromium", "chromium"),
        ]
    };
    roots.extend(
        paths
            .iter()
            .map(|&(browser, path)| (browser, base.join(path))),
    );
    roots
}

fn account(browser: &str, dir: &str) -> String {
    let suffix: String = dir
        .chars()
        .map(|c| {
            if c.is_ascii_alphanumeric() || "._-".contains(c) {
                c
            } else {
                '-'
            }
        })
        .collect();
    format!("{browser}-{suffix}")
}

/// 同一资料可以同时有实时库和旧库。禁止把归一化后重名的目录合并。
fn discover(old: Option<&Connection>) -> Result<BTreeMap<String, Profile>> {
    let mut found = BTreeMap::new();
    for (browser, base) in roots() {
        if !base.is_dir() {
            continue;
        }
        for folder in fs::read_dir(base)? {
            let folder = folder?;
            let history = folder.path().join("History");
            if !folder.file_type()?.is_dir() || !history.is_file() || history.is_symlink() {
                continue;
            }
            let dir = folder
                .file_name()
                .into_string()
                .map_err(|_| anyhow::anyhow!("资料目录名无效"))?;
            let key = account(browser, &dir);
            ensure!(!found.contains_key(&key), "资料标识冲突");
            found.insert(
                key,
                Profile {
                    browser,
                    dir,
                    history: Some(history),
                },
            );
        }
    }
    if let Some(db) = old {
        let mut stmt = db.prepare("SELECT DISTINCT profile FROM archive")?;
        for dir in stmt.query_map([], |row| row.get::<_, String>(0))? {
            let dir = dir?;
            let p = found
                .entry(account("chrome", &dir))
                .or_insert_with(|| Profile {
                    browser: "chrome",
                    dir: dir.clone(),
                    history: None,
                });
            ensure!(p.dir == dir, "旧归档资料标识冲突");
        }
    }
    Ok(found)
}

fn send(mut rows: Rows<'_>, id: &str, p: &Profile, cursor: &mut Value, legacy: bool) -> Result<()> {
    let transitions = [
        "link",
        "typed",
        "auto_bookmark",
        "auto_subframe",
        "manual_subframe",
        "generated",
        "auto_toplevel",
        "form_submit",
        "reload",
        "keyword",
        "keyword_generated",
    ];
    let mut batch = Vec::new();
    let prefix = format!("{}:{}:", p.browser, p.dir);
    while let Some(row) = rows.next()? {
        let visit: i64 = row.get(1)?;
        let stamp: i64 = row.get(2)?;
        if legacy {
            cursor["vault_row"] = json!(row.get::<_, i64>(0)?)
        } else {
            cursor["last_visit_id"] = json!(visit);
            cursor["last_visit_time"] = json!(stamp);
        }
        if stamp <= 0 {
            continue;
        }
        let at = DateTime::from_timestamp_micros(stamp - 11_644_473_600_000_000)
            .context("访问时间超出范围")?
            .to_rfc3339_opts(SecondsFormat::Millis, true);
        let mut data = json!({"browser":p.browser,"profile":p.dir,"visit_id":visit});
        if let Some(t) = row.get::<_, Option<i64>>(5)? {
            data["transition_raw"] = json!(t);
            data["transition"] = json!(transitions.get((t & 255) as usize).unwrap_or(&"other"));
        }
        if let Some(d) = row.get::<_, Option<i64>>(6)?.filter(|v| *v > 0) {
            data["visit_duration_ms"] = json!(d / 1000);
        }
        if let Some(parent) = row.get::<_, Option<i64>>(7)?.filter(|v| *v > 0) {
            data["from_visit"] = json!(format!("{prefix}{parent}"));
        }
        let url: Option<String> = row.get(3)?;
        let title: Option<String> = row.get(4)?;
        batch.push(json!({"id":format!("{prefix}{visit}"),"kind":"visit","at":at,"url":url,"title":title,"data":data,"identity_time":stamp}));
        if batch.len() == 256 {
            println!(
                "{}",
                json!({"type":"records","account":id,"stream":"visits","records":batch})
            );
            batch.clear();
        }
    }
    if !batch.is_empty() {
        println!(
            "{}",
            json!({"type":"records","account":id,"stream":"visits","records":batch})
        );
    }
    Ok(())
}

/// 只在临时副本上打开 SQLite，检查上次访问时间以识别编号重用。
fn live(path: &Path, id: &str, p: &Profile, cursor: &mut Value) -> Result<()> {
    let tmp = tempfile::tempdir()?;
    for name in ["History", "History-wal", "History-journal"] {
        let src = path.with_file_name(name);
        if name == "History" || src.try_exists()? {
            ensure!(src.symlink_metadata()?.is_file(), "历史数据库不是普通文件");
            fs::copy(src, tmp.path().join(name))?;
        }
    }
    let db = Connection::open(tmp.path().join("History"))?;
    db.pragma_update(None, "query_only", true)?;
    let mut last = cursor["last_visit_id"].as_i64().unwrap_or(0);
    let previous: Option<i64> = db
        .query_row("SELECT visit_time FROM visits WHERE id=?", [last], |r| {
            r.get(0)
        })
        .optional()?;
    if previous.is_none() || previous != cursor["last_visit_time"].as_i64() {
        last = 0
    }
    let mut columns = Vec::new();
    for name in ["transition", "visit_duration", "from_visit"] {
        let present: bool = db.query_row(
            "SELECT EXISTS(SELECT 1 FROM pragma_table_info('visits') WHERE name=?)",
            [name],
            |r| r.get(0),
        )?;
        columns.push(if present {
            format!("v.{name}")
        } else {
            "NULL".to_string()
        });
    }
    let mut stmt=db.prepare(&format!("SELECT v.id,v.id,v.visit_time,u.url,u.title,{} FROM visits v JOIN urls u ON v.url=u.id WHERE v.id>? ORDER BY v.id",columns.join(",")))?;
    send(stmt.query([last])?, id, p, cursor, false)?;
    Ok(())
}

fn run() -> Result<()> {
    let req: Value = serde_json::from_reader(std::io::stdin().lock())?;
    let old = dirs::data_dir()
        .map(|d| d.join("Chrome History Vault/Archive.sqlite"))
        .filter(|path| req["no_vault"] != true && path.is_file())
        .map(|path| Connection::open_with_flags(path, OpenFlags::SQLITE_OPEN_READ_ONLY))
        .transpose()?;
    let profiles = discover(old.as_ref())?;
    if req["op"] == "accounts" {
        let accounts: Vec<_> = profiles
            .iter()
            .map(|(id, p)| json!({"account":id,"display_name":format!("{} · {}",p.browser,p.dir)}))
            .collect();
        println!("{}", json!({"type":"accounts","accounts":accounts}));
        return Ok(());
    }
    ensure!(req["op"] == "sync", "未知请求");
    let id = req["account"].as_str().context("缺少账号")?;
    let p = profiles.get(id).context("浏览器用户资料已变化")?;
    let mut cursor = req["cursor"].clone();
    if cursor.is_null() {
        cursor = json!({})
    }
    ensure!(cursor.is_object(), "游标无效");
    println!("{}", json!({"type":"begin","account":id}));
    if let Some(history) = &p.history {
        live(history, id, p, &mut cursor)?
    }
    if let Some(db) = old.filter(|_| p.browser == "chrome") {
        let mut stmt=db.prepare("SELECT id,visit_id,visit_time,url,title,NULL,NULL,NULL FROM archive WHERE profile=? AND id>? ORDER BY id")?;
        let last = cursor["vault_row"].as_i64().unwrap_or(0);
        send(stmt.query((&p.dir, last))?, id, p, &mut cursor, true)?;
    }
    println!("{}", json!({"type":"end","account":id,"cursor":cursor}));
    Ok(())
}
fn main() {
    if let Err(e) = run() {
        println!("{}", json!({"type":"error","message":e.to_string()}));
        std::process::exit(1);
    }
}
