//! Android 构建脚本：把 vendored libfko（fwknop 2.6.10 SPA 客户端库）静态编译进
//! libeasyssh_android.so，供 knockFire 的 SPA 单包授权（src-tauri/src/spa.rs 同款线格式）。
//!
//! vendor 源码位于 `../../src-tauri/vendor-libfko/`（只读引用，任务边界：
//! crates/easyssh-android 之外的文件零修改）。编译分支逻辑与 crates/easyssh-ohos/build.rs
//! / src-tauri/build.rs 逐字一致（R-20261122-002 + R-20261202 修正）：
//! - CARGO_CFG_TARGET_OS 判定 **target** 而非 host（android/ohos 等 build 在
//!   Windows 宿主跑 build.rs 时 target_os 仍是 windows，但 android target 走 POSIX 分支）；
//! - bionic 与 musl 同面：命令行宏补开 POSIX 头（HAVE_UNISTD_H 等），<endian.h> bionic 自带；
//! - Windows target（host cargo build 提取 uniffi 元数据）走 WIN32 分支 + advapi32。
fn main() {
    let manifest = std::env::var("CARGO_MANIFEST_DIR").expect("CARGO_MANIFEST_DIR");
    // crates/easyssh-android → crates → EasySSH（逐级 parent 构造，不 canonicalize：
    // cc-rs 对 canonicalize 出的 `\\?\B:\...` UNC 前缀路径会原样传给 cl.exe，
    // MSVC 打不开 `\\?\` 源文件（C1083），Windows host check 实测踩坑——ohos 同款规避）
    let root = std::path::Path::new(&manifest)
        .parent() // crates
        .and_then(|p| p.parent()) // EasySSH
        .expect("crate 目录层级异常");
    let fko = root.join("src-tauri").join("vendor-libfko");
    if !fko.join("fko.h").exists() {
        panic!(
            "vendor-libfko 源码目录缺失: {}（应为 EasySSH/src-tauri/vendor-libfko）",
            fko.display()
        );
    }

    let mut build = cc::Build::new();
    build
        .include(&fko)
        .define("HAVE_CONFIG_H", None)
        .define("SHA2_USE_MEMSET_MEMCPY", None) // sha2.c 默认走 bzero/bcopy，MSVC 需 memset 路径
        .define("HAVE_MEMSET", None) // fko_common.h bzero 兜底宏开关
        .warnings(false)
        .opt_level(2);

    let target_os = std::env::var("CARGO_CFG_TARGET_OS").unwrap_or_default();
    if target_os == "android" {
        // liblog：真机取证 alog() 直写 logcat
        println!("cargo:rustc-link-lib=log");
    }
    if target_os == "windows" {
        build.define("WIN32", None); // fwknop 源内 Win32 随机源/timeb 分支开关
        // MSVC 下 getlogin.c 使用 advapi32!GetUserNameA（fwknop win32/ 移植 shim）
        println!("cargo:rustc-link-lib=advapi32");
    } else {
        for d in [
            "HAVE_UNISTD_H",
            "HAVE_SYS_TIME_H",
            "HAVE_TIME_H",
            "HAVE_ERRNO_H",
            "HAVE_NETINET_IN_H",
            "HAVE_SYS_SOCKET_H",
            "HAVE_SYS_TYPES_H",
            "HAVE_ENDIAN_H",
        ] {
            build.define(d, "1");
        }
        // Android bionic：features.h 非 strict 模式默认 _XOPEN_SOURCE=700，
        // fko_user.c:81 据此走 `cuserid(NULL)` 分支；但 bionic 头无 cuserid 声明且
        // libc.so 无导出符号（仅 getlogin）——编译期隐式声明报错。宏重定向到
        // getlogin()（bionic 实测导出，语义即 fwknop 客户端 fallback 链的下一环；
        // username 也可由 SPA 包内显式 spoof 覆盖）。与 ohos musl 同一修法。
        build.flag("-Dcuserid(x)=getlogin()");
    }

    // 与 src-tauri/build.rs / ohos 同一文件清单（排除 server/pcap、gpgme、fko_utests）。
    for f in [
        "base64.c",
        "cipher_funcs.c",
        "digest.c",
        "fko_client_timeout.c",
        "fko_decode.c",
        "fko_digest.c",
        "fko_encode.c",
        "fko_encryption.c",
        "fko_error.c",
        "fko_funcs.c",
        "fko_hmac.c",
        "fko_message.c",
        "fko_nat_access.c",
        "fko_rand_value.c",
        "fko_server_auth.c",
        "fko_timestamp.c",
        "fko_user.c",
        "getlogin.c",
        "fko_util.c",
        "hmac.c",
        "md5.c",
        "rijndael.c",
        "sha1.c",
        "sha2.c",
        "sha3.c",
        "strlcat.c",
        "strlcpy.c",
    ] {
        build.file(fko.join(f));
    }
    build.compile("fko");
}
