<?php
/**
 * /api/update/check.php —— 升级检测动态层（归因关联第二期,v5.1.6）
 *
 * 说明：客户端请求路径保持 /api/update/check 不变（nginx location = 精确匹配转本文件）。
 * 行为 = 读同目录静态信封文件 check（sync.js 发布时生成的 AES-256-GCM + HMAC-SHA256 时效
 * 签名信封）原样回传，并仅当「客户端 IP 名下存在窗内(≤7天)未满额下载票据」时，在响应 JSON
 * 顶层追加 download_ticket 字段：
 *   - 该字段为明文随机数，不参与签名(HMAC 只覆盖 ts.nonce.ct.tag)与解密链路；
 *   - 老版本客户端不认识该字段自动忽略，升级协议完全兼容；
 *   - 新版客户端(updater.rs)读取并持久化到 cfgDir/download-ticket.json，此后每次统计上报
 *     附带 tok，服务端凭 tok 精确归因/重归因（下载在网络 A、运行在网络 B 也能关联）。
 * 绝不修改信封加密字段(ct/tag/nonce)；静态文件缺失或非法时原样透传（不阻断升级检测）。
 *
 * v5.2.5 修复「升级响应已过期」：客户端自某版本起对信封 ts 做 ±15 分钟时效校验，而静态信封
 * 的 ts 是 sync.js 发布时烤死的，超过窗口即全军覆没。本层在回传前动态刷新 ts 并用密封密钥的
 * HKDF(macKey) 重算 HMAC（mac 覆盖 ts.nonce.ct.tag；ct 的 GCM AAD 为空，ts 不参与解密，
 * 密文/标签/nonce 原样保留）。密钥与客户端同源(update-keys.json)，重算失败(密钥不匹配等)
 * 时原样透传静态信封，退化为旧行为。
 *
 * dualfmt-fix 2026-12-30：S-01 之后桌面客户端（5.4.1 与 5.4.2 updater 逐字节相同，均为
 * GET /api/update/check，请求体不含版本字段）统一协议 = v1 信封 + 明文清单内 `ed25519`
 * Ed25519 签名（easyssh-core/src/ota_sign.rs::verify_manifest）。存量静态信封的清单缺
 * `ed25519` 字段 → 客户端报「升级清单缺少 Ed25519 签名…已拒绝安装」。本层动态补救：
 *   1) 用 sealKey 解密静态信封得到清单；
 *   2) 清单缺 ed25519 时，按 ota_sign canonical 串签名后补字段；
 *   3) 用 sealKey 重新 AES-256-GCM 密封（新 nonce），随后与 ts 刷新统一重算 HMAC。
 * 任一步失败 → 回退 v5.2.5 行为（ts 刷新/透传），不造假信封。
 *
 * canonical 签名串与 Rust ota_sign.rs::OtaManifestFields::canonical_message 逐字节一致
 * （顺序固定，sha256 小写化，size 为 u64 十进制，encUrl 原样，末尾换行）：
 *   "ESSH-UPDATE-MANIFEST-SIG-V1\nlatestVersion=…\nreleasedAt=…\nfile=…\nsha256=…\nsize=…\nencUrl=…\n"
 * exe 条目选取：kind=exe 或 file 以 .exe 结尾，且带 encUrl（与 parse_manifest_fields 一致）。
 * 私钥：Ed25519 种子(32B, base64, # 注释行忽略) 存
 *   /www/wwwroot/data/ota-ed25519-desktop.key（0600 www:www，不入库不出网）；
 *   对应公钥 = 客户端编译期嵌入 OTA_PUBKEY_B64（指纹 48fa5a439c7dc385）。
 */

header('Content-Type: application/json; charset=utf-8');
header('Cache-Control: no-store');

$static = __DIR__ . '/check';
$raw = is_readable($static) ? (string)file_get_contents($static) : '';
if ($raw === '') {
  http_response_code(404);
  header('Content-Type: text/plain; charset=utf-8');
  echo 'check envelope missing';
  exit;
}
$env = json_decode($raw, true);
if (!is_array($env) || ($env['v'] ?? 0) != 1 || ($env['alg'] ?? '') !== 'A256GCM-HS256') {
  // 信封异常：原样透传，让客户端按既有校验逻辑报错（不吞错、不造假信封）
  echo $raw;
  exit;
}

/* ---- v5.2.5: 动态刷新 ts 并重签 HMAC ---- */
/** HKDF-SHA256 (RFC 5869)，单块 OKM(≤32 字节) */
function upd_hkdf_sha256(string $ikm, string $salt, string $info, int $len): string {
  $prk = hash_hmac('sha256', $ikm, $salt, true);
  $okm = hash_hmac('sha256', $info . chr(1), $prk, true);
  return substr($okm, 0, $len);
}
/** 读取密封密钥列表(与 sync.js 同源)；命中即用，读不到返回空数组 */
function upd_master_keys(): array {
  static $cached = null;
  if ($cached !== null) return $cached;
  $candidates = [
    '/www/wwwroot/data/update-keys.json',
    '/opt/dsh/workspace/easyssh-site/tools/update-keys.json',
  ];
  $keys = [];
  foreach ($candidates as $p) {
    $raw = is_readable($p) ? (string)@file_get_contents($p) : '';
    if ($raw === '') continue;
    $j = json_decode($raw, true);
    if (!is_array($j)) continue;
    foreach (['masterKeyBase64', 'masterPrevBase64'] as $f) {
      $b = base64_decode((string)($j[$f] ?? ''), true);
      if ($b !== false && strlen($b) === 32) $keys[] = $b;
    }
    if ($keys) break;
  }
  $cached = $keys;
  return $keys;
}
/** 客户端同款 mac_key：HKDF-SHA256(master, "easyssh-update-check-v1", "hmac-sha256", 32) */
function upd_mac_key(string $master): string {
  return upd_hkdf_sha256($master, 'easyssh-update-check-v1', 'hmac-sha256', 32);
}
$oldTs = (int)($env['ts'] ?? 0);
$oldMacData = $oldTs . '.' . ($env['nonce'] ?? '') . '.' . ($env['ct'] ?? '') . '.' . ($env['tag'] ?? '');
$sealKey = null;
foreach (upd_master_keys() as $k) {
  $want = base64_encode(hash_hmac('sha256', $oldMacData, upd_mac_key($k), true));
  if (hash_equals($want, (string)($env['mac'] ?? ''))) { $sealKey = $k; break; }
}

/* ---- dualfmt-fix: 清单缺 ed25519 时动态加签并重密封（失败则回退透传，不造假） ---- */
/** ota_sign canonical 待签串；无 exe 条目返回 null（与 parse_manifest_fields 同规则） */
function upd_ota_canonical(array $manifest): ?string {
  $entry = null;
  foreach (($manifest['files'] ?? []) as $f) {
    if (!is_array($f)) continue;
    $isExe = (($f['kind'] ?? '') === 'exe')
      || str_ends_with(strtolower((string)($f['file'] ?? '')), '.exe');
    if ($isExe && isset($f['encUrl'], $f['file'])) { $entry = $f; break; }
  }
  if ($entry === null) return null;
  return 'ESSH-UPDATE-MANIFEST-SIG-V1'
    . "\nlatestVersion=" . (string)($manifest['latestVersion'] ?? '')
    . "\nreleasedAt=" . (string)($manifest['releasedAt'] ?? '')
    . "\nfile=" . (string)$entry['file']
    . "\nsha256=" . strtolower((string)$entry['sha256'])
    . "\nsize=" . (string)($entry['size'] ?? 0)
    . "\nencUrl=" . (string)$entry['encUrl']
    . "\n";
}
/** Ed25519 detached 签名(base64)；私钥不可读/格式非法/sodium 缺失返回 null */
function upd_ota_sign(string $canonical): ?string {
  static $failed = false;
  if ($failed || !function_exists('sodium_crypto_sign_seed_keypair')) return null;
  $keyPath = '/www/wwwroot/data/ota-ed25519-desktop.key';
  $keyRaw = is_readable($keyPath) ? (string)@file_get_contents($keyPath) : '';
  if ($keyRaw === '') { $failed = true; return null; }
  $b64 = '';
  foreach (preg_split('/\r?\n/', $keyRaw) as $line) {
    $line = trim($line);
    if ($line === '' || $line[0] === '#') continue;
    $b64 .= $line;
  }
  $seed = base64_decode($b64, true);
  if ($seed === false || strlen($seed) !== 32) { $failed = true; return null; }
  try {
    $kp = sodium_crypto_sign_seed_keypair($seed);
    $sig = sodium_crypto_sign_detached($canonical, sodium_crypto_sign_secretkey($kp));
    return base64_encode($sig);
  } catch (\Throwable $e) {
    $failed = true;
    return null;
  }
}
$resealed = false;
if ($sealKey !== null) {
  $encKey = upd_hkdf_sha256($sealKey, 'easyssh-update-check-v1', 'aes-256-gcm', 32);
  $pt = openssl_decrypt(
    base64_decode((string)$env['ct']),
    'aes-256-gcm', $encKey, OPENSSL_RAW_DATA,
    base64_decode((string)$env['nonce']),
    base64_decode((string)$env['tag'])
  );
  if ($pt !== false) {
    $manifest = json_decode($pt, true);
    if (is_array($manifest) && !isset($manifest['ed25519'])) {
      $canon = upd_ota_canonical($manifest);
      $sig = $canon !== null ? upd_ota_sign($canon) : null;
      if ($sig !== null) {
        // Ed25519 确定性签名：同清单签名值稳定；JSON 重编码不改字段语义
        $manifest['ed25519'] = $sig;
        $newPt = json_encode($manifest, JSON_UNESCAPED_SLASHES | JSON_UNESCAPED_UNICODE);
        $nonce = random_bytes(12);
        $tag = '';
        $ct = openssl_encrypt($newPt, 'aes-256-gcm', $encKey, OPENSSL_RAW_DATA, $nonce, $tag);
        if ($ct !== false) {
          $env['nonce'] = base64_encode($nonce);
          $env['ct'] = base64_encode($ct);
          $env['tag'] = base64_encode($tag);
          $resealed = true;
        }
      }
    }
  }
}
// ts 刷新 + HMAC 重算（dualfmt 重密封后同样必须重算：mac 覆盖新 ct/nonce/tag）
if ($sealKey !== null) {
  $env['ts'] = (int)round(microtime(true) * 1000);
  $macData = $env['ts'] . '.' . $env['nonce'] . '.' . $env['ct'] . '.' . $env['tag'];
  $env['mac'] = base64_encode(hash_hmac('sha256', $macData, upd_mac_key($sealKey), true));
}
// 密钥不匹配/缺失时不动信封：客户端按 ts 校验报过期，行为与修复前一致（不造假签名）

// 下发判定：同完整 IP + 窗内(≤7天) + 未满额(归因设备<10)的最近一张票
require_once __DIR__ . '/../stats/common.php';
$now = st_now_ms();
$ip = fb_client_ip();
$tok = null;
$tickets = st_tickets_load()['tickets'];
foreach ($tickets as $k => $t) {
  if (!is_array($t) || (string)($t['ip'] ?? '') !== (string)$ip) continue;
  if (!st_ticket_available($t)) continue;
  $ts = (int)($t['ts'] ?? 0);
  if ($ts > $now + 60 * 1000) continue;                       // 时钟偏移容忍
  if ($now - $ts > ST_TICKET_WINDOW_MS) continue;             // 只下发窗内票据
  if ($tok === null || $ts > (int)($tickets[$tok]['ts'] ?? 0)) $tok = (string)$k;
}
if ($tok !== null) $env['download_ticket'] = $tok;

echo json_encode($env, JSON_UNESCAPED_SLASHES);
