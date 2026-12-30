<?php
/**
 * ICP 页脚配置 API（2026-12-15）
 * GET  : 公开读取 assets/data/site-config.json（icpShow / icpText）
 * POST : 管理员写入。鉴权复用 api/feedback/keys.php 的 admin_user + admin_hash（bcrypt），
 *        不新增任何密钥文件。请求体 JSON：{user, pass, icpShow, icpText}
 */
header('Content-Type: application/json; charset=utf-8');
header('Cache-Control: no-store');

$cfg  = dirname(__DIR__, 2) . '/assets/data/site-config.json';
$keys = __DIR__ . '/../feedback/keys.php';

function icp_out($o, $c = 200) {
  http_response_code($c);
  echo json_encode($o, JSON_UNESCAPED_UNICODE);
  exit;
}

$default = ['icpShow' => false, 'icpText' => ''];

if ($_SERVER['REQUEST_METHOD'] === 'GET') {
  if (!is_readable($cfg)) icp_out($default);
  $j = json_decode((string)file_get_contents($cfg), true);
  icp_out(is_array($j) ? $j : $default);
}

if ($_SERVER['REQUEST_METHOD'] !== 'POST') icp_out(['ok' => false, 'message' => 'method not allowed'], 405);

$body = json_decode((string)file_get_contents('php://input'), true);
if (!is_array($body)) icp_out(['ok' => false, 'message' => 'bad body'], 400);

if (!is_readable($keys)) icp_out(['ok' => false, 'message' => 'server keys missing'], 500);
$lines = file($keys, FILE_IGNORE_NEW_LINES);
if (!$lines || count($lines) < 2) icp_out(['ok' => false, 'message' => 'server keys broken'], 500);
$k = json_decode(implode("\n", array_slice($lines, 1)), true);
if (!is_array($k) || empty($k['admin_user']) || empty($k['admin_hash'])) icp_out(['ok' => false, 'message' => 'server keys broken'], 500);

$user = isset($body['user']) ? (string)$body['user'] : '';
$pass = isset($body['pass']) ? (string)$body['pass'] : '';
if ($user === '' || !hash_equals((string)$k['admin_user'], $user)
    || !password_verify($pass, (string)$k['admin_hash'])) {
  icp_out(['ok' => false, 'message' => 'auth failed'], 401);
}

$icpShow = !empty($body['icpShow']);
$icpText = trim((string)($body['icpText'] ?? ''));
if (strlen($icpText) > 360) icp_out(['ok' => false, 'message' => 'icpText too long'], 400);

$json = json_encode(['icpShow' => $icpShow, 'icpText' => $icpText],
                    JSON_UNESCAPED_UNICODE | JSON_PRETTY_PRINT);
if (@file_put_contents($cfg, $json, LOCK_EX) === false) icp_out(['ok' => false, 'message' => 'write failed'], 500);
@chmod($cfg, 0644);
@chown($cfg, 'www');
@chgrp($cfg, 'www');
icp_out(['ok' => true, 'icpShow' => $icpShow, 'icpText' => $icpText]);
