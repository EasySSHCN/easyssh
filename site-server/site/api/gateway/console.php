<?php
/**
 * POST /api/gateway/console.php —— 网关代下管理台统一代理（EasySSH · gw-admin-console.html 专用后端）
 * （GW-CONSOLE-20261203：把 easyssh-gateway /admin/* 管理面经受站长会话开放给网关代下管理台单页。
 *   网关绑定 127.0.0.1、nginx 不转发 /admin/*；Admin Key 只存在于服务器 keys.php，绝不下发浏览器。）
 *
 * 鉴权：与 api/gateway/audit.php 同模式——POST JSON { user, token, action, ... }，
 *   经 api/feedback/common.php 的 fb_check_token() 校验站长会话；会话失效返回 401。
 *
 * 配置：__DIR__/keys.php（gateway_url / gateway_admin_key，与 audit.php 完全同源；
 *   gateway_host / gateway_port 为可选对外展示字段）。
 *
 * 动作（JSON body，全部需 user+token）：
 *   status                                        → { ok, revoke_total, resources, gateway_display }
 *   audit {limit?, user?, event?, resource?, result?} → { ok, count, events:[...] }
 *   audit_delete {entries:[{timestamp,user}]}（1-500） → { ok, removed }
 *   audit_clear {user}                            → { ok, removed }
 *   audit_csv                                     → text/csv 直通（网关 /admin/audit.csv，同过滤参数）
 *   issue {sub, roles?, ttl_seconds?}             → { ok, token, expires_in, token_type }
 *   revoke {action:"revoke"|"status"|"clear", tokens?} → 网关原样 JSON
 *   res_register {owner, mode?, host, port?, label?}   → 网关原样（direct 模式网关侧 SSH banner 试连）
 *   res_delete {id}                               → 网关原样
 *   static_register {id, host, port, name?}       → { ok, message, id, backend }
 *
 * 错误结构：{ ok:false, message:"..." }；会话无效 401；配置缺失 500；网关不可达/拒绝 502。
 */

require __DIR__ . '/../feedback/common.php';

if (($_SERVER['REQUEST_METHOD'] ?? '') !== 'POST') fb_fail('仅支持 POST', 405);
$in = json_decode((string)file_get_contents('php://input'), true);
if (!is_array($in)) fb_fail('请求体必须是 JSON');
$action = (string)($in['action'] ?? '');
$user   = (string)($in['user'] ?? '');
$token  = (string)($in['token'] ?? '');
if (!fb_check_token($user, $token)) fb_fail('未登录或登录已过期，请重新登录', 401);

/* ---------- 网关配置（keys.php 人工放置；缺失 = 未部署） ---------- */
$keysFile = __DIR__ . '/keys.php';
if (!is_readable($keysFile)) fb_fail('网关配置缺失（api/gateway/keys.php 未放置），请联系管理员', 500);
$keys = json_decode((string)preg_replace('/^<\?php exit\(0\); \?>\s*/', '', (string)file_get_contents($keysFile)), true);
if (!is_array($keys) || empty($keys['gateway_url']) || empty($keys['gateway_admin_key'])) {
  fb_fail('网关配置不完整（gateway_url / gateway_admin_key 缺失）', 500);
}
$gwBase = rtrim((string)$keys['gateway_url'], '/');
$gwKey  = (string)$keys['gateway_admin_key'];
$gwHost = (string)($keys['gateway_host'] ?? '');
$gwPort = (string)($keys['gateway_port'] ?? '');

/* ---------- 统一网关调用（X-Admin-Key + 管理员来源 IP 转发） ---------- */
function gw_call($gwBase, $gwKey, $method, $path, $body = null) {
  $ip = (string)($_SERVER['REMOTE_ADDR'] ?? '');
  $hdrs = "X-Admin-Key: " . $gwKey . "\r\nUser-Agent: easyssh-site-console-proxy\r\n"
    . ($ip !== '' ? "X-Admin-Client-IP: " . $ip . "\r\nX-Real-IP: " . $ip . "\r\n" : "");
  $opts = ['http' => ['method' => $method, 'timeout' => 8, 'header' => $hdrs, 'ignore_errors' => true]];
  if ($body !== null) {
    $opts['http']['header'] .= "Content-Type: application/json\r\n";
    $opts['http']['content'] = (string)json_encode($body, JSON_UNESCAPED_UNICODE);
  }
  $ctx = stream_context_create($opts);
  $resp = @file_get_contents($gwBase . $path, false, $ctx);
  $status = 0;
  foreach (($http_response_header ?? []) as $h) {
    if (preg_match('#^HTTP/\S+\s+(\d{3})#', $h, $m)) { $status = (int)$m[1]; break; }
  }
  return [$resp, $status];
}
function gw_json_or_fail($resp, $status, $fallbackMsg) {
  if ($resp === false) fb_fail('网关不可达（easyssh-gateway 连接失败或超时），请稍后重试', 502);
  $j = json_decode((string)$resp, true);
  if (!is_array($j)) fb_fail('网关返回错误（HTTP ' . ($status ?: '?') . '）：' . mb_substr(trim((string)$resp), 0, 160), 502);
  if (($j['ok'] ?? false) !== true) {
    $msg = isset($j['message']) ? (string)$j['message'] : (isset($j['error']) ? (string)$j['error'] : $fallbackMsg);
    fb_fail('网关返回错误（HTTP ' . ($status ?: '?') . '）：' . $msg, 502);
  }
  return $j;
}
function gw_json_out($arr) {
  header('Content-Type: application/json; charset=utf-8');
  header('Cache-Control: no-store');
  echo json_encode($arr, JSON_UNESCAPED_UNICODE);
  exit;
}
function gw_str($v, $max = 254) {
  $s = trim((string)$v);
  return ($s === '' || mb_strlen($s) > $max) ? null : $s;
}

switch ($action) {

  /* ---------- 运行状态：撤销黑名单条数 + 动态资源全量 ---------- */
  case 'status': {
    list($r1, $s1) = gw_call($gwBase, $gwKey, 'POST', '/admin/revoke', ['action' => 'status']);
    $j1 = ($r1 !== false) ? json_decode((string)$r1, true) : null;
    $revokeTotal = (is_array($j1) && ($j1['ok'] ?? false) === true) ? (int)($j1['total'] ?? 0) : null;
    list($r2, $s2) = gw_call($gwBase, $gwKey, 'GET', '/admin/resource');
    $j2 = ($r2 !== false) ? json_decode((string)$r2, true) : null;
    $resources = (is_array($j2) && ($j2['ok'] ?? false) === true && isset($j2['resources']) && is_array($j2['resources']))
      ? array_values($j2['resources']) : null;
    if ($revokeTotal === null && $resources === null) fb_fail('网关不可达（easyssh-gateway 连接失败或超时），请稍后重试', 502);
    gw_json_out(['ok' => true, 'revoke_total' => $revokeTotal, 'resources' => $resources,
      'gateway_display' => ($gwHost !== '' ? $gwHost . ($gwPort !== '' ? ':' . $gwPort : '') : '')]);
  }

  /* ---------- 网关审计（服务端过滤：user/event/resource/result，limit 50/100/200） ---------- */
  case 'audit': {
    $limit = (int)($in['limit'] ?? 100);
    if (!in_array($limit, [50, 100, 200], true)) $limit = 100;
    $q = ['limit' => $limit];
    foreach (['user', 'event', 'resource', 'result'] as $k) {
      $v = gw_str($in[$k] ?? '', 128);
      if ($v !== null) $q[$k] = $v;
    }
    list($resp, $status) = gw_call($gwBase, $gwKey, 'GET', '/admin/audit?' . http_build_query($q));
    $j = gw_json_or_fail($resp, $status, '网关响应格式异常');
    if (!isset($j['events']) || !is_array($j['events'])) fb_fail('网关响应格式异常（events 缺失）', 502);
    gw_json_out(['ok' => true, 'count' => (int)($j['count'] ?? count($j['events'])),
      'events' => array_values($j['events'])]);
  }

  /* ---------- 批量删除审计事件（后台勾选删除；1-500 条） ---------- */
  case 'audit_delete': {
    $items = $in['entries'] ?? [];
    if (!is_array($items) || !count($items) || count($items) > 500) fb_fail('entries 为空或超限（1-500）');
    $clean = [];
    foreach ($items as $it) {
      if (!is_array($it)) fb_fail('entries 格式不正确');
      $ts = $it['timestamp'] ?? null;
      $u  = gw_str($it['user'] ?? '', 254);
      if (!is_numeric($ts) || $u === null) fb_fail('存在不合法的审计条目');
      $clean[] = ['timestamp' => (int)$ts, 'user' => $u];
    }
    list($resp, $status) = gw_call($gwBase, $gwKey, 'POST', '/admin/audit-delete', ['entries' => $clean]);
    $j = gw_json_or_fail($resp, $status, '网关删除失败');
    gw_json_out(['ok' => true, 'removed' => (int)($j['removed'] ?? 0),
      'message' => '已删除 ' . (int)($j['removed'] ?? 0) . ' 条审计记录']);
  }

  /* ---------- 按用户清空全部关联审计（账号删除/注销场景） ---------- */
  case 'audit_clear': {
    $u = gw_str($in['user'] ?? '', 254);
    if ($u === null) fb_fail('user 为空或超长');
    list($resp, $status) = gw_call($gwBase, $gwKey, 'POST', '/admin/audit-clear', ['user' => $u]);
    $j = gw_json_or_fail($resp, $status, '网关清空失败');
    gw_json_out(['ok' => true, 'removed' => (int)($j['removed'] ?? 0),
      'message' => '已清除用户 ' . $u . ' 的 ' . (int)($j['removed'] ?? 0) . ' 条审计记录']);
  }

  /* ---------- 审计 CSV 导出（直通；同过滤参数） ---------- */
  case 'audit_csv': {
    $q = [];
    foreach (['user', 'event', 'resource', 'result'] as $k) {
      $v = gw_str($in[$k] ?? '', 128);
      if ($v !== null) $q[$k] = $v;
    }
    list($resp, $status) = gw_call($gwBase, $gwKey, 'GET', '/admin/audit.csv' . ($q ? '?' . http_build_query($q) : ''));
    if ($resp === false) fb_fail('网关不可达（easyssh-gateway 连接失败或超时），请稍后重试', 502);
    header('Content-Type: text/csv; charset=utf-8');
    header('Cache-Control: no-store');
    header('Content-Disposition: attachment; filename="easyssh-gateway-audit.csv"');
    echo (string)$resp;
    exit;
  }

  /* ---------- token 签发（管理员内部端点代理） ---------- */
  case 'issue': {
    $sub = gw_str($in['sub'] ?? '', 64);
    if ($sub === null) fb_fail('sub 为空或超长（1-64 字符）');
    $rolesIn = $in['roles'] ?? [];
    if (is_string($rolesIn)) $rolesIn = explode(',', $rolesIn);
    if (!is_array($rolesIn)) fb_fail('roles 格式不正确');
    $roles = [];
    foreach ($rolesIn as $r) { $r = trim((string)$r); if ($r !== '' && mb_strlen($r) <= 32) $roles[] = $r; }
    if (count($roles) > 8) fb_fail('roles 数量超限（≤8）');
    $ttl = max(0, (int)($in['ttl_seconds'] ?? 0));
    $body = ['sub' => $sub, 'roles' => $roles, 'ttl_seconds' => $ttl];
    list($resp, $status) = gw_call($gwBase, $gwKey, 'POST', '/admin/issue', $body);
    $j = gw_json_or_fail($resp, $status, '签发失败');
    gw_json_out(['ok' => true, 'token' => (string)($j['token'] ?? ''),
      'expires_in' => (int)($j['expires_in'] ?? 0), 'token_type' => (string)($j['token_type'] ?? 'Bearer')]);
  }

  /* ---------- token 吊销 / 黑名单（revoke|status|clear） ---------- */
  case 'revoke': {
    $ra = trim((string)($in['action'] ?? ''));
    if (!in_array($ra, ['revoke', 'status', 'clear'], true)) fb_fail('action 非法（revoke/status/clear）');
    $body = ['action' => $ra];
    if ($ra === 'revoke') {
      $tokens = $in['tokens'] ?? [];
      if (!is_array($tokens) || !count($tokens) || count($tokens) > 1000) fb_fail('tokens 为空或超限（1-1000）');
      $clean = [];
      foreach ($tokens as $t) { $t = trim((string)$t); if ($t !== '') $clean[] = $t; }
      if (!count($clean)) fb_fail('tokens 为空');
      $body['tokens'] = $clean;
    }
    list($resp, $status) = gw_call($gwBase, $gwKey, 'POST', '/admin/revoke', $body);
    $j = gw_json_or_fail($resp, $status, '吊销操作失败');
    gw_json_out($j);
  }

  /* ---------- 动态资源：登记（direct/agent；direct 网关侧 SSH banner 试连） ---------- */
  case 'res_register': {
    $owner = gw_str($in['owner'] ?? '', 254);
    if ($owner === null || !strpos($owner, '@') || preg_match('/\s/', $owner)) fb_fail('owner 邮箱非法');
    $mode = strtolower(trim((string)($in['mode'] ?? 'direct')));
    if (!in_array($mode, ['direct', 'agent'], true)) fb_fail('mode 非法（direct/agent）');
    $host = gw_str($in['host'] ?? '', 253);
    if ($host === null) fb_fail('host 为空或超长');
    $port = (int)($in['port'] ?? 22);
    if ($port < 1 || $port > 65535) fb_fail('port 非法（1-65535）');
    $body = ['action' => 'register', 'owner' => strtolower($owner), 'mode' => $mode, 'host' => $host, 'port' => $port];
    $label = gw_str($in['label'] ?? '', 64);
    if ($label !== null) $body['label'] = $label;
    list($resp, $status) = gw_call($gwBase, $gwKey, 'POST', '/admin/resource', $body);
    $j = gw_json_or_fail($resp, $status, '登记失败');
    gw_json_out($j);
  }

  /* ---------- 动态资源：删除 ---------- */
  case 'res_delete': {
    $id = gw_str($in['id'] ?? '', 128);
    if ($id === null) fb_fail('id 为空或超长');
    list($resp, $status) = gw_call($gwBase, $gwKey, 'POST', '/admin/resource', ['action' => 'delete', 'id' => $id]);
    $j = gw_json_or_fail($resp, $status, '删除失败');
    gw_json_out($j);
  }

  /* ---------- 静态资源运行时注册（无需重启网关；config.toml 持久化仍需运维窗口） ---------- */
  case 'static_register': {
    $id = gw_str($in['id'] ?? '', 128);
    if ($id === null) fb_fail('id 为空或超长（1-128 字符）');
    $host = gw_str($in['host'] ?? '', 253);
    if ($host === null) fb_fail('host 为空或超长');
    $port = (int)($in['port'] ?? 0);
    if ($port < 1 || $port > 65535) fb_fail('port 非法（1-65535）');
    $body = ['id' => $id, 'host' => $host, 'port' => $port];
    $name = gw_str($in['name'] ?? '', 128);
    if ($name !== null) $body['name'] = $name;
    list($resp, $status) = gw_call($gwBase, $gwKey, 'POST', '/admin/register-resource', $body);
    $j = gw_json_or_fail($resp, $status, '注册失败');
    gw_json_out($j);
  }

  default:
    fb_fail('action 非法', 400);
}
