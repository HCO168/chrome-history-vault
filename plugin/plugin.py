"""独立 Chromium 访问记录插件。只读历史副本及旧版累计归档。"""
import datetime as dt
import json
import os
from pathlib import Path
import re
import shutil
import sqlite3
import sys
import tempfile
from contextlib import closing


def emit(kind, **fields):
    print(json.dumps(dict(type=kind, **fields)))


def roots():
    home = Path.home()
    brave = "BraveSoftware/Brave-Browser"
    if sys.platform == "darwin":
        base = home / "Library/Application Support"
        paths = dict(chrome="Google/Chrome", edge="Microsoft Edge", brave=brave,
                     arc="Arc/User Data", chromium="Chromium")
    elif sys.platform == "win32":
        base = Path(os.environ["LOCALAPPDATA"])
        paths = {k: v + "/User Data" for k, v in
                 dict(chrome="Google/Chrome", edge="Microsoft/Edge", brave=brave, chromium="Chromium").items()}
        for arc in base.glob("Packages/TheBrowserCompany.Arc_*/LocalCache/Local/Arc/User Data"):
            yield "arc", arc
    else:
        base = Path(os.getenv("XDG_CONFIG_HOME", home / ".config"))
        paths = dict(chrome="google-chrome", edge="microsoft-edge", brave=brave, chromium="chromium")
        yield "chromium", home / "snap/chromium/common/chromium"
        for key, app in (("chrome", "com.google.Chrome"), ("chromium", "org.chromium.Chromium"),
                         ("brave", "com.brave.Browser")):
            yield key, home / ".var/app" / app / "config" / paths[key]
    for key, path in paths.items():
        yield key, base / path


def legacy():
    if sys.platform == "darwin":
        base = Path.home() / "Library/Application Support"
    elif sys.platform == "win32":
        base = Path(os.environ["APPDATA"])
    else:
        base = Path(os.getenv("XDG_DATA_HOME", Path.home() / ".local/share"))
    return base / "Chrome History Vault/Archive.sqlite"


def readonly(path):
    return closing(sqlite3.connect(path.as_uri() + "?mode=ro", uri=True))


def profiles(vault):
    entries = {}
    for browser, root in roots():
        if not root.is_dir():
            continue
        for folder in sorted(root.iterdir()):
            history = folder / "History"
            if folder.is_symlink() or history.is_symlink() or not history.is_file():
                continue
            key = (browser, folder.name)
            if key in entries:
                raise ValueError("检测到重名的浏览器资料，无法安全合并")
            entries[key] = history
    if vault:
        with readonly(vault) as db:
            for (profile,) in db.execute("SELECT DISTINCT profile FROM archive"):
                entries.setdefault(("chrome", profile), None)
    result = {}
    for (browser, profile), path in entries.items():
        account = browser + "-" + re.sub(r"[^A-Za-z0-9._-]", "-", profile)
        if account in result:
            raise ValueError("浏览器账号标识冲突")
        result[account] = (browser, profile, path)
    return result


TRANSITIONS = "link typed auto_bookmark auto_subframe manual_subframe generated auto_toplevel form_submit reload keyword keyword_generated".split()


def send(rows, account, browser, profile, cursor, old=False):
    batch = []
    for row, visit, stamp, url, title, transition, duration, parent in rows:
        if old:
            cursor["vault_row"] = row
        else:
            cursor.update(last_visit_id=visit, last_visit_time=stamp)
        if not stamp or stamp <= 0:
            continue
        at = dt.datetime(1601, 1, 1) + dt.timedelta(microseconds=stamp)
        data = dict(browser=browser, profile=profile, visit_id=visit)
        prefix = f"{browser}:{profile}:"
        if transition is not None:
            code = transition & 255
            data.update(transition_raw=transition, transition=TRANSITIONS[code] if code < len(TRANSITIONS) else "other")
        if duration and duration > 0:
            data["visit_duration_ms"] = duration // 1000
        if parent:
            data["from_visit"] = prefix + str(parent)
        batch.append(dict(id=prefix + str(visit), kind="visit", at=at.isoformat(timespec="milliseconds") + "Z",
                          url=url or None, title=title or None, data=data, identity_time=stamp))
        if len(batch) == 256:
            emit("records", account=account, stream="visits", records=batch)
            batch = []
    if batch:
        emit("records", account=account, stream="visits", records=batch)


def live(history, account, browser, profile, cursor):
    with tempfile.TemporaryDirectory() as folder:
        copy = Path(folder) / "History"
        for suffix in ("", "-wal", "-journal"):
            src = history.with_name("History" + suffix)
            if not suffix or src.is_file():
                shutil.copyfile(src, copy.with_name(src.name))
        with closing(sqlite3.connect(copy)) as db:
            db.execute("PRAGMA query_only=ON")
            last = cursor.get("last_visit_id", 0)
            if db.execute("SELECT visit_time FROM visits WHERE id=?", (last,)).fetchone() != (cursor.get("last_visit_time"),):
                last = 0
            cols = {r[1] for r in db.execute("PRAGMA table_info(visits)")}
            optional = ",".join("v." + c if c in cols else "NULL"
                                for c in ("transition", "visit_duration", "from_visit"))
            rows = db.execute(f"""SELECT v.id,v.id,v.visit_time,u.url,u.title,{optional}
                FROM visits v JOIN urls u ON u.id=v.url WHERE v.id>? ORDER BY v.id""", (last,))
            send(rows, account, browser, profile, cursor)


def run(request):
    vault = None if request.get("no_vault") or not legacy().is_file() else legacy()
    found = profiles(vault)
    if request["op"] == "accounts":
        emit("accounts", accounts=[dict(account=k, display_name=f"{b} · {p}") for k, (b, p, _) in found.items()])
        return
    account = request["account"]
    if request["op"] != "sync" or account not in found:
        raise ValueError("浏览器用户资料已变化")
    browser, profile, history = found[account]
    emit("begin", account=account)
    cursor = request.get("cursor") or {}
    if history:
        live(history, account, browser, profile, cursor)
    if browser == "chrome" and vault:
        with readonly(vault) as db:
            rows = db.execute("""SELECT id,visit_id,visit_time,url,title,NULL,NULL,NULL
                FROM archive WHERE profile=? AND id>? ORDER BY id""", (profile, cursor.get("vault_row", 0)))
            send(rows, account, browser, profile, cursor, True)
    emit("end", account=account, cursor=cursor)


if __name__ == "__main__":
    try:
        run(json.load(sys.stdin))
    except (OSError, sqlite3.Error, ValueError, KeyError, OverflowError) as error:
        emit("error", message=str(error) if isinstance(error, ValueError) else "无法读取浏览器历史或旧归档")
        sys.exit(1)
