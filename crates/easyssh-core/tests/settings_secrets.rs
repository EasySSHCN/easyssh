//! 方案 §3.1③b：`config.json` 的 **settings 整段**纳入秘密字段加解密/掩码（单测）。
//!
//! 被测对象（全部来自 `easyssh-core` 公开 API，走真实 `ConfigStore::save` / `load` 链路）：
//!   - 秘密表：`secret_paths(SecretScope::Settings)`（数据源是 config.rs 里**唯一那张表**）
//!   - 非秘密清单：`SETTINGS_NON_SECRET_KEYS`（键名 + 分类 + 证据 文件:行）
//!   - 掩码：`mask_config_secrets` / `mask_settings_secrets`（与加解密同一遍历入口）
//!
//! 四条测试对应 brief 的 ①②③④：
//!   ① `settings_secret_slots_encrypt_decrypt_and_mask`      三态正确（settings 每个 secret 槽位）
//!   ② `settings_path_and_normal_fields_are_never_encrypted` path/normal 字段逐字节不变
//!   ③ `legacy_plaintext_settings_secret_...`                旧明文配置可加载 + 读侧可用 + 下次保存后无明文
//!   ④ `settings_keys_are_all_classified_or_fail_loudly`      结构性防漏（新秘密字段忘登记 → 红）
//!
//! 断言口径提醒：本文件对"表"的断言全部**从表本身读取**，不另抄一份路径清单，
//! 否则测试与实现会一起漂移（同族教训：验证替身形状失真 → 假绿）。
use std::collections::BTreeSet;
use std::fs;
use std::path::{Path, PathBuf};

use serde_json::{json, Value};

use easyssh_core::config::{
    mask_config_secrets, mask_settings_secrets, secret_paths, Config, ConfigStore, SecretScope,
    ENC_PREFIX, SECRET_MASK, SETTINGS_NON_SECRET_KEYS,
};

/* ============================ 测试辅助 ============================ */

fn tmp_store(tag: &str) -> (ConfigStore, PathBuf) {
    let dir = std::env::temp_dir().join(format!(
        "easyssh-31c-settings-{}-{}-{}",
        tag,
        std::process::id(),
        std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map(|d| d.as_nanos())
            .unwrap_or(0)
    ));
    fs::create_dir_all(&dir).unwrap();
    (ConfigStore::new(dir.clone()), dir)
}

/// 按表项路径写值（`"a"` / `"a.b"`；容器不存在则创建）
fn put_path(v: &mut Value, path: &str, val: &str) {
    match path.split_once('.') {
        Some((container, key)) => {
            let obj = v.as_object_mut().expect("settings 必须是对象");
            let child = obj.entry(container).or_insert_with(|| json!({}));
            child
                .as_object_mut()
                .expect("秘密字段的容器必须是对象")
                .insert(key.into(), json!(val));
        }
        None => {
            v.as_object_mut()
                .expect("settings 必须是对象")
                .insert(path.into(), json!(val));
        }
    }
}

/// 按表项路径取值（缺键返回 None）
fn get_path<'a>(v: &'a Value, path: &str) -> Option<&'a Value> {
    match path.split_once('.') {
        Some((container, key)) => v.get(container)?.get(key),
        None => v.get(path),
    }
}

fn as_str_at<'a>(v: &'a Value, path: &str) -> Option<&'a str> {
    get_path(v, path).and_then(|x| x.as_str())
}

/// 读磁盘上 config.json 的 `settings` 段（**未解密**，用于断言"落盘形态"）
fn disk_settings(store: &ConfigStore) -> Value {
    let raw = fs::read_to_string(store.config_file()).expect("读回 config.json");
    let root: Value = serde_json::from_str(&raw).expect("config.json 必须是合法 JSON");
    root.get("settings").cloned().unwrap_or(Value::Null)
}

/// settings 段的**真实全形样例**（手工维护，取自仓库取证：ui/js/settings.js 的 appSettings 写入点、
/// state.js:24 默认值、configstate.rs:144 knownHosts、geo.rs:99 geoToken、lib.rs:989 apiBase）。
/// ④ 用它做"分类闭包"断言：样例里的每个叶子键都必须被分类（秘密表 或 allow-list），
/// 分类清单里的每一项也必须在样例里出现——两边任何一边漂移都红。
fn settings_sample() -> Value {
    json!({
        "fontFamily": "Consolas",
        "fontSize": 14,
        "encoding": "utf8",
        "theme": "dracula",
        "theme2": "dark",
        "scrollback": 5000,
        "copyOnSelect": false,
        "sessionLogEnabled": true,
        "sessionLogDir": "C:/Users/demo/easyssh/logs",
        "lang": "zh-CN",
        "statsEnabled": true,
        "quickCommands": [{ "name": "系统信息", "cmd": "uname -a" }],
        "termRenderer": "auto",
        "cursorStyle": "block",
        "cursorBlink": false,
        "taskbarPinDismissed": true,
        "knownHosts": { "10.0.0.5:22": "SHA256:abcdef" },
        "apiBase": "https://api.easyssh.cn",
        "geoToken": "geo-token-plain",
        "webdavCfg": {
            "url": "https://dav.example.com/dav",
            "username": "davuser",
            "password": "dav-pw-plain",
            "filename": "easyssh-backup.esshbak"
        }
    })
}

/// 子键是**动态数据**而非 schema 字段的容器（值形态：`{"<host>:<port>": "<指纹>"}`）。
/// 这些容器整体按一个字段分类，其内部键不得参与"字段面"统计（否则分母里全是主机名）。
const DYNAMIC_MAP_KEYS: [&str; 1] = ["knownHosts"];

/// 收集对象树里的**叶子键路径**（`a` / `a.b`；对象继续下钻，数组/标量为叶子）
fn collect_leaf_paths(v: &Value, prefix: &str, out: &mut BTreeSet<String>) {
    let Some(obj) = v.as_object() else { return };
    for (k, child) in obj {
        let path = if prefix.is_empty() {
            k.clone()
        } else {
            format!("{prefix}.{k}")
        };
        if child.is_object() && !DYNAMIC_MAP_KEYS.contains(&path.as_str()) {
            collect_leaf_paths(child, &path, out);
        } else {
            out.insert(path);
        }
    }
}

/// `/pass|token|secret|apikey|key/i`（不引入 regex 依赖，逐子串判定）
fn is_secret_like(name: &str) -> bool {
    let n = name.to_ascii_lowercase();
    ["pass", "token", "secret", "apikey", "key"]
        .iter()
        .any(|k| n.contains(k))
}

fn settings_secret_paths() -> Vec<&'static str> {
    secret_paths(SecretScope::Settings).collect()
}

fn allow_list_paths() -> BTreeSet<&'static str> {
    SETTINGS_NON_SECRET_KEYS.iter().map(|(k, _)| *k).collect()
}

/* ============================ ① 三态 ============================ */

#[test]
fn settings_secret_slots_encrypt_decrypt_and_mask() {
    let (store, dir) = tmp_store("t1");

    // 表内容钉住：settings 作用域就是这 2 项（改表必须同时改这条测试 + 证据）
    let paths = settings_secret_paths();
    assert_eq!(
        paths,
        vec!["webdavCfg.password", "geoToken"],
        "settings 秘密表内容变了，请同步取证与 ④ 的样例"
    );

    let mut settings = settings_sample();
    for p in &paths {
        put_path(&mut settings, p, &format!("plain:{p}"));
    }
    // 会话侧顺带放一个秘密：证明 mask_config_secrets 用**同一遍历器**同时覆盖两个容器
    let mut cfg = Config {
        sessions: json!([{ "host": "h", "port": 22, "username": "u", "password": "sess-pw" }]),
        settings,
    };
    store.save(&mut cfg, None).expect("save");

    // ---- ①a 加密态：settings 每个 secret 槽位都以 enc:v1: 开头，原串不在磁盘上 ----
    let disk = disk_settings(&store);
    let raw = fs::read_to_string(store.config_file()).unwrap();
    for p in &paths {
        let v = as_str_at(&disk, p).unwrap_or_else(|| panic!("{p} 落盘后应仍存在"));
        assert!(v.starts_with(ENC_PREFIX), "{p} 未加密: {v}");
        assert!(
            !raw.contains(&format!("plain:{p}")),
            "{p} 的明文出现在 config.json 里: {raw}"
        );
    }
    // 非秘密字段不得被这套加密流程改写（此处只做"没有密文前缀"的粗筛，逐字节见 ②）
    assert_eq!(disk["webdavCfg"]["username"], "davuser");
    assert_eq!(disk["webdavCfg"]["url"], "https://dav.example.com/dav");

    // ---- ①b 解密态：回读逐槽位还原（读路径同时接受明文/密文，这里是密文分支） ----
    let back = store.load().expect("load");
    for p in &paths {
        assert_eq!(
            as_str_at(&back.settings, p),
            Some(format!("plain:{p}").as_str()),
            "{p} 解密未还原"
        );
    }
    assert_eq!(back.sessions[0]["password"], "sess-pw", "会话侧解密不受影响");

    // ---- ①c 掩码态：全配置入口，settings 与 sessions 一起走同一遍历器 ----
    let mut sessions = back.sessions.clone();
    let mut settings = back.settings.clone();
    mask_config_secrets(&mut sessions, &mut settings);
    for p in &paths {
        assert_eq!(
            as_str_at(&settings, p),
            Some(SECRET_MASK),
            "{p} 掩码未命中（加密与掩码不是同一张表？）"
        );
    }
    assert_eq!(sessions[0]["password"], SECRET_MASK, "会话侧掩码失效（遍历器回归？）");
    // 掩码不制造/不波及非秘密字段
    assert_eq!(settings["webdavCfg"]["username"], "davuser", "掩码误伤 WebDAV 用户名");
    assert_eq!(settings["knownHosts"]["10.0.0.5:22"], "SHA256:abcdef", "掩码误伤已知主机指纹");

    // 空值保持空值（不得凭空造出"这里有凭据"）
    let mut empty = json!({ "webdavCfg": { "password": "", "url": "https://x" }, "geoToken": "" });
    mask_settings_secrets(&mut empty);
    assert_eq!(empty["webdavCfg"]["password"], "", "空值必须保持空值");
    assert_eq!(empty["geoToken"], "");

    let _ = fs::remove_dir_all(&dir);
}

/* ============================ ② 防误伤 ============================ */

#[test]
fn settings_path_and_normal_fields_are_never_encrypted() {
    let (store, dir) = tmp_store("t2");
    let original = settings_sample();
    let mut cfg = Config {
        sessions: json!([]),
        settings: original.clone(),
    };
    store.save(&mut cfg, None).expect("save");

    let disk = disk_settings(&store);
    for (path, reason) in SETTINGS_NON_SECRET_KEYS {
        let before = get_path(&original, path).unwrap_or_else(|| panic!("{path} 不在样例里（{reason}）"));
        let after = get_path(&disk, path)
            .unwrap_or_else(|| panic!("{path} 落盘后消失（{reason}）"));
        // 逐字节：JSON 序列化后完全一致 ⇒ 既没被加密，也没被改写类型/顺序
        assert_eq!(
            serde_json::to_string(after).unwrap(),
            serde_json::to_string(before).unwrap(),
            "{path} 落盘后被改动/加密了（分类应为 {reason}）"
        );
        assert!(
            !serde_json::to_string(after).unwrap().contains(ENC_PREFIX),
            "{path} 出现密文前缀（把 path/normal 误当秘密）"
        );
    }

    // 回读同样逐字节一致（防"落盘没加密但回读被解密改写"）
    let back = store.load().expect("load");
    for (path, reason) in SETTINGS_NON_SECRET_KEYS {
        assert_eq!(
            get_path(&back.settings, path).map(|v| serde_json::to_string(v).unwrap()),
            get_path(&original, path).map(|v| serde_json::to_string(v).unwrap()),
            "{path} 回读被改动（{reason}）"
        );
    }

    // 高价值断言：WebDAV 地址/用户名/远端文件名必须**明文可用**（这是最容易误伤的三项）
    assert_eq!(
        as_str_at(&back.settings, "webdavCfg.url"),
        Some("https://dav.example.com/dav"),
        "把 WebDAV 地址加密了 → 主密码解锁前会拿密文当 URL 用"
    );
    assert_eq!(as_str_at(&back.settings, "webdavCfg.username"), Some("davuser"));
    assert_eq!(
        as_str_at(&back.settings, "webdavCfg.filename"),
        Some("easyssh-backup.esshbak")
    );
    // 会话日志目录是**路径**：不得加密（否则解锁前会把密文当目录）
    assert_eq!(
        as_str_at(&back.settings, "sessionLogDir"),
        Some("C:/Users/demo/easyssh/logs"),
        "把目录路径加密了（path 类字段必须保持原样）"
    );

    // 掩码也不得碰这些字段
    let mut masked = back.settings.clone();
    mask_settings_secrets(&mut masked);
    for (path, reason) in SETTINGS_NON_SECRET_KEYS {
        assert_eq!(
            get_path(&masked, path).map(|v| serde_json::to_string(v).unwrap()),
            get_path(&original, path).map(|v| serde_json::to_string(v).unwrap()),
            "{path} 被掩码了（{reason}）"
        );
    }

    let _ = fs::remove_dir_all(&dir);
}

/* ============================ ③ 旧明文平滑迁移 ============================ */

#[test]
fn legacy_plaintext_settings_secret_loads_and_is_encrypted_on_next_save() {
    let (store, dir) = tmp_store("t3");
    // 真实历史形态：无 schemaVersion、settings.webdavCfg.password 明文、会话用户写成 user
    let legacy = r#"{
      "sessions":[{ "host":"h", "port":22, "user":"ops", "password":"legacy-sess-pw" }],
      "settings":{
        "lang":"zh-CN",
        "geoToken":"legacy-geo-token",
        "webdavCfg":{ "url":"https://dav.old.example.com/dav", "username":"olduser",
                      "password":"legacy-dav-pw", "filename":"old.esshbak" }
      }
    }"#;
    fs::write(store.config_file(), legacy).unwrap();

    // ---- ③a 读：明文原样可用（判据是 `enc:v1:` 前缀，不是 schemaVersion） ----
    let cfg = store.load().expect("含明文 settings 秘密字段的旧配置必须能加载");
    assert_eq!(
        as_str_at(&cfg.settings, "webdavCfg.password"),
        Some("legacy-dav-pw"),
        "读侧必须原样返回明文口令（否则 WebDAV 推送会拿空/错口令）"
    );
    assert_eq!(as_str_at(&cfg.settings, "geoToken"), Some("legacy-geo-token"));
    assert_eq!(
        as_str_at(&cfg.settings, "webdavCfg.url"),
        Some("https://dav.old.example.com/dav"),
        "URL 不得被误伤"
    );
    assert_eq!(cfg.sessions[0]["password"], "legacy-sess-pw", "会话明文同样原样可用");
    assert_eq!(cfg.sessions[0]["username"], "ops", "user→username 迁移不受影响");
    assert_eq!(
        store.schema_version_on_disk(),
        Some(2),
        "旧文件（缺 schemaVersion）加载后应写回当前版本"
    );

    // ---- ③b 写：下一次保存后磁盘上不得再有明文（settings 与 sessions 同口径） ----
    let mut cfg = cfg;
    store.save(&mut cfg, None).expect("save");
    let raw = fs::read_to_string(store.config_file()).unwrap();
    for plain in ["legacy-dav-pw", "legacy-geo-token", "legacy-sess-pw"] {
        assert!(
            !raw.contains(plain),
            "下次保存后明文 {plain} 仍在磁盘上（settings 段未过秘密表？）: {raw}"
        );
    }
    assert_eq!(
        raw.matches(ENC_PREFIX).count(),
        3,
        "应有 3 个槽位成为密文（会话 password + webdavCfg.password + geoToken）: {raw}"
    );

    // ---- ③c 再读：还原（写链路与读链路闭环） ----
    let again = store.load().expect("加密后必须可回读");
    assert_eq!(as_str_at(&again.settings, "webdavCfg.password"), Some("legacy-dav-pw"));
    assert_eq!(as_str_at(&again.settings, "geoToken"), Some("legacy-geo-token"));
    assert_eq!(again.sessions[0]["password"], "legacy-sess-pw");
    // 幂等：再存一次不得二次加密（enc:v1: 前缀守卫）
    let mut again = again;
    store.save(&mut again, None).unwrap();
    let raw2 = fs::read_to_string(store.config_file()).unwrap();
    assert_eq!(
        raw2.matches(ENC_PREFIX).count(),
        3,
        "重复保存不得产生嵌套密文: {raw2}"
    );
    let third = store.load().unwrap();
    assert_eq!(as_str_at(&third.settings, "webdavCfg.password"), Some("legacy-dav-pw"));

    let _ = fs::remove_dir_all(&dir);
}

/* ============================ ④ 结构性防漏 ============================ */

/// 本仓库根（`crates/easyssh-core` 上两级）。只有在本仓库内跑测试时才存在。
fn repo_root() -> Option<PathBuf> {
    let root = Path::new(env!("CARGO_MANIFEST_DIR")).join("../..");
    root.join("ui/js/settings.js").exists().then_some(root)
}

fn walk_ext(dir: &Path, ext: &str, out: &mut Vec<PathBuf>) {
    let Ok(rd) = fs::read_dir(dir) else { return };
    for entry in rd.flatten() {
        let p = entry.path();
        if p.is_dir() {
            walk_ext(&p, ext, out);
        } else if p.extension().and_then(|x| x.to_str()) == Some(ext) {
            out.push(p);
        }
    }
}

/// 从 UI 源码抽 `appSettings.<name>` 使用点（settings 段的真实字段名来源）
fn scan_js_app_settings(src: &str, out: &mut BTreeSet<String>) {
    const PAT: &str = "appSettings.";
    let mut idx = 0usize;
    while let Some(pos) = src[idx..].find(PAT) {
        let start = idx + pos + PAT.len();
        let name: String = src[start..]
            .chars()
            .take_while(|c| c.is_ascii_alphanumeric() || *c == '_')
            .collect();
        if !name.is_empty() {
            out.insert(name);
        }
        idx = start;
    }
}

/// 从 Rust 源码抽 `settings.get("<key>")` / `settings["<key>"]` 读取点
fn scan_rust_settings_keys(src: &str, out: &mut BTreeSet<String>) {
    for pat in [".settings.get(\"", "settings[\""] {
        let mut idx = 0usize;
        while let Some(pos) = src[idx..].find(pat) {
            let start = idx + pos + pat.len();
            let Some(len) = src[start..].find('"') else { break };
            let key = &src[start..start + len];
            if !key.is_empty() {
                out.insert(key.to_string());
            }
            idx = start + len;
        }
    }
}

#[test]
fn settings_keys_are_all_classified_or_fail_loudly() {
    // ---------- A. 分类闭包：样例 ⇄ (秘密表 ∪ allow-list) ----------
    let mut fixture = BTreeSet::new();
    collect_leaf_paths(&settings_sample(), "", &mut fixture);

    let mut classified: BTreeSet<String> = allow_list_paths().into_iter().map(|s| s.to_string()).collect();
    for p in settings_secret_paths() {
        classified.insert(p.to_string());
    }

    let unclassified: Vec<&String> = fixture.difference(&classified).collect();
    assert!(
        unclassified.is_empty(),
        "settings 样例里出现**未分类**字段 {unclassified:?}：\
         请判断它是不是秘密——是则登记进 config.rs 的 SECRET_FIELDS（Settings 作用域），\
         否则登记进 SETTINGS_NON_SECRET_KEYS（必须带分类与证据）"
    );
    let stale: Vec<&String> = classified.difference(&fixture).collect();
    assert!(
        stale.is_empty(),
        "分类清单里有 {stale:?} 但 settings 样例里没有：字段已下线请删表项，\
         否则本测试会失去判据（分母漂移）"
    );

    // ---------- B. brief ④ 的核心断言：/pass|token|secret|apikey|key/i 命中必须已登记 ----------
    let secret_set: BTreeSet<&str> = settings_secret_paths().into_iter().collect();
    let mut hits = 0usize;
    for path in &fixture {
        let leaf = path.rsplit('.').next().unwrap_or(path);
        if is_secret_like(path) || is_secret_like(leaf) {
            hits += 1;
            assert!(
                secret_set.contains(path.as_str()),
                "settings 字段 `{path}` 名字像秘密（/pass|token|secret|apikey|key/i 命中）\
                 却既不在秘密表、也没被显式放行 —— 新加的凭据字段忘了登记？"
            );
        }
    }
    assert!(hits >= 2, "秘密命中数 {hits} 异常：样例应至少含 webdavCfg.password 与 geoToken");

    // ---------- C. allow-list 每条必须带**理由**（LEAD 追加要求 2） ----------
    let mut seen = BTreeSet::new();
    for (key, reason) in SETTINGS_NON_SECRET_KEYS {
        assert!(!key.is_empty(), "allow-list 出现空键名");
        assert!(seen.insert(key), "allow-list 键名重复: {key}");
        let reason = reason.trim();
        assert!(!reason.is_empty(), "allow-list `{key}` 缺理由：将来可把真秘密塞进来绕过测试");
        let (class, evidence) = reason.split_once('·').unwrap_or_else(|| {
            panic!("allow-list `{key}` 的理由必须形如 `分类 · 证据(文件:行)`，实际: {reason}")
        });
        assert!(
            matches!(class.trim(), "normal" | "path"),
            "allow-list `{key}` 的分类必须是 normal/path，实际: {class:?}"
        );
        let evidence = evidence.trim();
        // LEAD 2026-12-13 追加：理由必须"可追溯到代码"——≥10 字节且含代码引用
        //（文件名.扩展 或 :行号），防"不是秘密"这类假理由把真秘密塞进 allow-list。
        assert!(
            evidence.len() >= 10,
            "allow-list `{key}` 的证据太短（{evidence:?}）：必须 ≥10 字符并给出可追溯依据"
        );
        assert!(
            evidence.contains(':'),
            "allow-list `{key}` 的证据必须含 文件:行 引用，实际: {evidence:?}"
        );
        let code_ref =
            evidence.rsplit('.').any(|seg| seg.starts_with("rs") || seg.starts_with("js") || seg.starts_with("py"))
            || evidence.split(':').any(|seg| seg.parse::<usize>().is_ok() && !seg.is_empty());
        assert!(
            code_ref,
            "allow-list `{key}` 的证据必须含代码引用（文件名.扩展 或 行号），实际: {evidence:?}"
        );
    }
    // 秘密表本身不得重复（重复项会让"两条表漂移"的隐患重新出现）
    let mut seen_secret = BTreeSet::new();
    for p in secret_paths(SecretScope::Session).chain(secret_paths(SecretScope::Settings)) {
        assert!(seen_secret.insert(p), "秘密表重复项: {p}");
    }
    // §3.1③ 原表必须保持 8 项（硬约束：不得改动现有行为）
    assert_eq!(
        secret_paths(SecretScope::Session).count(),
        8,
        "会话作用域必须仍是 8 项（§3.1③ 原表）"
    );

    // ---------- D. 秘密表每项都要有源码证据（防"凭空登记/拼错名"） ----------
    // 路径 → (文件, 该文件必须出现的证据串)
    const EVIDENCE: [(&str, &str, &str); 3] = [
        ("webdavCfg.password", "ui/js/settings.js", "webdavCfg"),
        ("webdavCfg.password", "ui/js/settings.js", "$('#bsDavPass').value"),
        ("geoToken", "src-tauri/src/geo.rs", "geoToken"),
    ];
    let evidence_paths: BTreeSet<&str> = EVIDENCE.iter().map(|(p, _, _)| *p).collect();
    assert_eq!(
        evidence_paths, secret_set,
        "秘密表与证据表不一致（新增 settings 秘密字段必须补证据）"
    );
    if let Some(root) = repo_root() {
        for (path, file, needle) in EVIDENCE {
            let full = root.join(file);
            let src = fs::read_to_string(&full)
                .unwrap_or_else(|e| panic!("读证据文件失败 {}: {e}", full.display()));
            assert!(
                src.contains(needle),
                "证据失配：{file} 里找不到 `{needle}`（{path} 的取证已过期？）"
            );
        }
    } else {
        eprintln!("[settings_secrets] 不在本仓库内运行，跳过 D 的文件级证据核对");
    }

    // ---------- E. 源码派生防漏：真实代码里出现的新秘密名必须已登记 ----------
    let Some(root) = repo_root() else {
        eprintln!(
            "[settings_secrets] 未找到 ui/js/settings.js，跳过 E（源码派生扫描）；\
             A~C 的确定性断言仍然生效"
        );
        return;
    };
    let mut names: BTreeSet<String> = BTreeSet::new();
    let mut js_files = Vec::new();
    walk_ext(&root.join("ui/js"), "js", &mut js_files);
    for f in &js_files {
        if let Ok(src) = fs::read_to_string(f) {
            scan_js_app_settings(&src, &mut names);
        }
    }
    let mut rs_files = Vec::new();
    walk_ext(&root.join("src-tauri/src"), "rs", &mut rs_files);
    for f in &rs_files {
        if let Ok(src) = fs::read_to_string(f) {
            scan_rust_settings_keys(&src, &mut names);
        }
    }
    assert!(
        !names.is_empty(),
        "源码扫描 0 命中（扫了 {} 个 js / {} 个 rs）——判据分母为 0，本测试已失去意义",
        js_files.len(),
        rs_files.len()
    );

    let registered_leaves: BTreeSet<String> = classified
        .iter()
        .map(|p| p.rsplit('.').next().unwrap_or(p).to_string())
        .collect();
    let offenders: Vec<&String> = names
        .iter()
        .filter(|n| is_secret_like(n) && !registered_leaves.contains(*n))
        .collect();
    assert!(
        offenders.is_empty(),
        "源码里新出现秘密样字段 {offenders:?}（扫描范围 ui/js/*.js + src-tauri/src/**/*.rs，\
         共 {} 个文件），但既不在秘密表也不在 allow-list —— \
         这是「新增凭据字段忘了登记」的现场，必须登记后再提交",
        js_files.len() + rs_files.len()
    );
    // 顺带把扫到的字段面记录下来，便于复核分母（打印不影响断言）
    eprintln!(
        "[settings_secrets] 源码派生 settings 字段面 {} 项（js {} / rs {}）: {:?}",
        names.len(),
        js_files.len(),
        rs_files.len(),
        names
    );
}
