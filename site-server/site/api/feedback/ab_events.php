<?php
/**
 * POST /api/feedback/ab_events.php —— ab-captcha 攻击事件读取（20261209a）
 * 动作（JSON body）：{ action:"abevents", user, token } → { ok, events:[...] }
 * 白名单与限速沿用 nginx 的 admin.php location（正则已加入 ab_events.php）；
 * token 校验同 admin.php（fb_check_token）；事件数据由本机 sidecar 提供。
 */
require __DIR__ . '/common.php';

if (($_SERVER['REQUEST_METHOD'] ?? '') !== 'POST') fb_fail('仅支持 POST', 405);
$in = json_decode(file_get_contents('php://input'), true);
if (!is_array($in)) fb_fail('请求体必须是 JSON');
$action = (string)($in['action'] ?? '');
$user = (string)($in['user'] ?? '');
$token = (string)($in['token'] ?? '');
if ($action !== 'abevents') fb_fail('未知操作', 400);
if (!fb_check_token($user, $token)) fb_fail('未登录或登录已过期，请重新登录', 401);

$raw = @file_get_contents('http://127.0.0.1:18127/ab/events');
$events = [];
if (is_string($raw) && $raw !== '') {
    $j = json_decode($raw, true);
    if (is_array($j) && isset($j['events']) && is_array($j['events'])) $events = $j['events'];
}
fb_json_out(['ok' => true, 'events' => $events]);
