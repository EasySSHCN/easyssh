<?php
/**
 * POST /api/feedback/ab_events.php —— ab-captcha 攻击事件读取/管理（20261209c）
 * 动作（JSON body）：
 *   { action:"abevents",        user, token }                → { ok, events:[...] }
 *   { action:"abevents_delete", user, token, indices:[n..] }  → { ok, removed, total }
 *   { action:"abevents_clear",  user, token }                → { ok, removed, total }
 * 白名单与限速沿用 nginx 的 admin.php location；token 校验同 admin.php（fb_check_token）。
 * 事件数据由本机 sidecar 提供（GET http://127.0.0.1:18127/ab/events，实时读 events.log）；
 * 删除/清空为 PHP 侧对 events.log 的 flock 截断重写——sidecar 每次读取均走文件，无需重启。
 * 「indices」为最后 200 条视图下标（与 GET /ab/events 的 slice(-200) 对齐），内部映射回文件真实行号；
 * 清空=清空当前 events.log 全部行（.1 轮转归档不动）。
 * 注意：events.log 须对 php-fpm 用户可写（本机已 chown www:www）；sidecar 5MB 轮转后新文件
 *       会回到 root 属主，届时删除/清空会报「无法打开事件日志(权限)」，需重新 chown
 *       （挂账 ab 栈归属会话改轮转策略或用 cron 轮转）。
 */
require __DIR__ . '/common.php';

if (($_SERVER['REQUEST_METHOD'] ?? '') !== 'POST') fb_fail('仅支持 POST', 405);
$in = json_decode(file_get_contents('php://input'), true);
if (!is_array($in)) fb_fail('请求体必须是 JSON');
$action = (string)($in['action'] ?? '');
$user = (string)($in['user'] ?? '');
$token = (string)($in['token'] ?? '');
if (!in_array($action, ['abevents', 'abevents_delete', 'abevents_clear'], true)) fb_fail('未知操作', 400);
if (!fb_check_token($user, $token)) fb_fail('未登录或登录已过期，请重新登录', 401);

$EVLOG = '/opt/ab-captcha/events.log';

if ($action === 'abevents') {
    $raw = @file_get_contents('http://127.0.0.1:18127/ab/events');
    $events = [];
    if (is_string($raw) && $raw !== '') {
        $j = json_decode($raw, true);
        if (is_array($j) && isset($j['events']) && is_array($j['events'])) $events = $j['events'];
    }
    fb_json_out(['ok' => true, 'events' => $events]);
}

/* ---- abevents_delete / abevents_clear：flock 截断重写 events.log ---- */
$fp = @fopen($EVLOG, 'c+');
if (!$fp) fb_fail('无法打开事件日志(权限)', 500);
if (!flock($fp, LOCK_EX)) { fclose($fp); fb_fail('无法锁定事件日志', 500); }
$lines = [];
while (($l = fgets($fp)) !== false) {
    $l = rtrim($l, "\r\n");
    if ($l !== '') $lines[] = $l;
}
$totalAll = count($lines);
$view = array_slice($lines, -200);          /* 与 sidecar GET /ab/events 同视图 */
$viewStart = $totalAll - count($view);      /* 视图首行在文件中的真实行号 */

if ($action === 'abevents_clear') {
    $removed = $totalAll;
    $kept = [];
} else {
    $idx = (isset($in['indices']) && is_array($in['indices'])) ? $in['indices'] : null;
    if ($idx === null) { flock($fp, LOCK_UN); fclose($fp); fb_fail('indices 参数非法'); }
    $del = [];
    $nView = count($view);
    foreach ($idx as $i) {
        $i = (int)$i;
        if ($i >= 0 && $i < $nView) $del[$viewStart + $i] = true;
    }
    $kept = [];
    $removed = 0;
    foreach ($lines as $i => $l) {
        if (isset($del[$i])) { $removed++; continue; }
        $kept[] = $l;
    }
}
$newContent = $kept ? implode("\n", $kept) . "\n" : '';
ftruncate($fp, 0);
rewind($fp);
fwrite($fp, $newContent);
fflush($fp);
flock($fp, LOCK_UN);
fclose($fp);

fb_json_out(['ok' => true, 'removed' => $removed, 'total' => $totalAll - $removed]);