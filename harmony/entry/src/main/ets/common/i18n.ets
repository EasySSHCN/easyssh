/* E1-E5 增强新增 UI 文案 · 四语言词条（zh/en/ko；与桌面端四语言口径 zh/zh-TW/en/ko 对齐，鸿蒙侧 zh 词条兼作繁体回退）。
 *
 * 工程现状：既有页面文案为硬编码中文、无 i18n 资源目录体系（仅 base/element 3 条系统词条）。
 * 本文件为「本次新增界面」（TerminalPage SFTP 面板 + ConfigPage 已信任主机区块）提供
 * 四语言轻量词条表：默认跟随系统语言（@ohos.i18n getSystemLanguage），未知语言回退 en。
 * 存量文案不动（避免单方面引入不完整 i18n 基建影响回归）；后续全工程 i18n 化可直接复用本表。
 *
 * 存量文案 i18n 化推广（本轮）：TerminalPage/ConfigPage/Index/GatewayApi/GatewayBridge 的
 * 全部 UI 硬编码文案并入本表（common./term./cfg./gw./kh.saved/kh.noneFirst/index. 前缀），
 * 并新增 tf() 模板函数承载动态拼接文案（位置占位 {0}..{n}，ArkTS 严格模式不接受
 * 内联对象字面量传参，故 tf 采用 string[] 位置参数）；rawfile（xterm Web 层）文案属
 * 另一体系，留待下一轮。
 */

import { i18n } from '@kit.LocalizationKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

const TAG = 'easyssh-i18n';

type Lang = 'zh' | 'en' | 'ko';

type Dict = Record<string, string>;

const ZH: Dict = {
  'sftp.title': 'SFTP 文件',
  'sftp.pathLabel': '路径',
  'sftp.pathPlaceholder': '远端路径，如 /etc',
  'sftp.ls': '列目录',
  'sftp.download': '下载',
  'sftp.empty': '暂无条目（先列目录）',
  'sftp.loading': '…读取中',
  'sftp.done': '下载完成',
  'sftp.fail': '失败',
  'sftp.notOpen': '未连接',
  'sftp.savedTo': '已保存到',
  'kh.title': '已信任主机（known_hosts）',
  'kh.empty': '暂无已信任主机（连接成功后自动采集指纹）',
  'kh.delete': '删除',
  'kh.clear': '清空全部',
  'kh.deleted': '已删除',
  'kh.cleared': '已清空全部指纹',

  /* ---- 存量文案 i18n 化推广（TerminalPage/ConfigPage/Index/GatewayApi/GatewayBridge） ---- */
  /* 公共 */
  'common.connect': '连接',
  'common.disconnect': '断开',
  'common.reconnect': '重连',
  'common.configBtn': '配置',
  'common.reissueBtn': '重新签发',
  'common.gotIt': '知道了',
  'common.optional': '可选',
  'common.authMethod': '认证方式',
  'common.manualClosed': '已手动断开',
  'common.clipEmpty': '✘ 剪贴板为空或非文本',
  'common.clipReadFail': '✘ 读剪贴板失败: {0}',
  /* 终端页 */
  'term.readyDirect': '待连接（H2 直连模式）',
  'term.readyGateway': '待连接（H2 网关隧道模式）',
  'term.hostEmpty': '主机为空',
  'term.connMode': '连接方式',
  'term.direct': '直连',
  'term.gatewayTunnel': '网关隧道',
  'term.password': '口令',
  'term.privateKey': '私钥',
  'term.host': '主机',
  'term.port': '端口',
  'term.user': '用户',
  'term.passLabel': '密码',
  'term.passphrase': '口令短语',
  'term.sshUser': 'SSH 用户',
  'term.sshPass': 'SSH 密码',
  'term.fingerprint': '指纹',
  'term.fpPlaceholder': 'SHA256:…（留空=首次采集并信任）',
  'term.pastePpkPh': '粘贴 PuTTY PPK（v2/v3，支持口令加密）内容',
  'term.pasteOpensshPh': '粘贴 OpenSSH 私钥（ed25519/rsa）',
  'term.pasteClipKey': '从剪贴板粘贴{0}',
  'term.connecting': '连接中 {0} …',
  'term.connectedDirect': '已连接 · shell 就绪',
  'term.connectedGw': '已连接 · 网关隧道 {0} · shell 就绪',
  'term.reconnectAttemptFail': '重连尝试失败（继续退避）：{0}',
  'term.reconnected': '已重连（第 {0} 次）· shell 已重建',
  'term.disconnected': '已断开',
  'term.disconnectedWhy': '已断开：{0}',
  'term.error': '错误：{0}',
  'term.pastedKey': '✔ 已从剪贴板填入密钥（{0} 字符，识别为 {1}）',
  'term.reconnectIn': '连接断开（{0}）· {1}s 后自动重连 第 {2}/{3} 次',
  'term.reconnectFailed': '自动重连失败（已试 {0} 次）：{1}',
  'term.tunnelReady': '隧道 :{0} 就绪 · russh 认证 {1}',
  'sftp.lsOkStatus': 'SFTP ✔ {0} · {1} 条',
  /* known_hosts 提示 */
  'kh.saved': 'known_hosts 已存：{0}',
  'kh.noneFirst': 'known_hosts 无记录：首次连接将采集并信任',
  /* 网关（Api/Bridge/页面共用） */
  'gw.tunnelConnecting': '网关隧道 {0}',
  'gw.cfgMissing': '网关配置缺失：地址/Token/资源 ID 需完整',
  'gw.retryIn': '网关连接失败，{0}ms 后重试（{1}/{2}）',
  'gw.unreachableExhausted': '网关不可达：已重试 {0}/{1} 次，停止重连',
  'gw.unreachableExhaustedWhy': '网关不可达：已重试 {0}/{1} 次，停止重连（{2}）',
  'gw.attempt': '尝试 {0}/{1}',
  'gw.reasonUnreachable': '网关不可达',
  'gw.tokenInvalidHint': 'Token 已过期或无效——请到 gw-admin 重新签发后更新配置',
  'gw.otpRequiredShort': '网关要求 OTP：请回配置页填写后重试',
  'gw.otpRequiredFull': '网关要求 OTP 二次认证：请填写 6 位动态码后重试',
  'gw.otpRequiredCfg': '网关要求 OTP 二次认证：请回配置页填写 6 位动态码',
  'index.otpBanner': '网关要求 OTP 二次认证——请回配置页填写 6 位动态码',
  'gw.cfgMissingSave': '配置缺失：请先在配置页保存网关参数',
  'gw.resourceMissing': '资源 ID 未配置',
  'gw.connectFail': '连接失败: {0}',
  'gw.connectException': 'connect 异常: {0}',
  'gw.hintAuthPlaceholderDenied': '账号密码登录未开放：生产网关请在官网服务台 gw-admin 签发 Token，认证方式选 Token (JWT)',
  'gw.hintAuthFailed': '认证失败：请检查 Token 或账号密码（HTTP 401/403）',
  'gw.hintResourceNotFound': '资源不存在：请确认资源 ID 与网关侧注册一致（HTTP 404）',
  'gw.hintUnreachable': '网关连接失败：请检查网关地址/端口/网络',
  'gw.hintUnknown': '网关未知错误：请查看网关服务端日志',
  'gw.invalidAddrSuffix': '（地址无效）',
  'gw.invalidAddr': '网关地址无效',
  'gw.loginOk': '登录成功',
  'gw.loginOkTtl': '登录成功：短期 JWT 有效 {0}s',
  'gw.loginNoTokenField': '登录响应缺少 token 字段',
  'gw.resListHttp': '资源列表请求失败（HTTP {0}）',
  'gw.resListFail': '资源列表拉取失败: {0}',
  /* 配置页 */
  'cfg.title': 'EasySSH · 网关配置',
  'cfg.subtitle': '壳内终端经 easyssh.cn 网关 WSS 隧道连接 SSH 资源；凭据在官网服务台 gw-admin 自助签发',
  'gw.baseLabel': '网关地址',
  'cfg.authTokenBtn': 'Token (JWT)（生产推荐）',
  'cfg.authUserpassBtn': '账号密码（仅 dev 网关）',
  'cfg.tokenLabel': 'Token（gw-admin「签发 token」结果）',
  'cfg.tokenPlaceholder': '粘贴签发的 Token (JWT)',
  'cfg.pasteTokenBtn': '从剪贴板粘贴 Token',
  'cfg.tokenTtlNote': 'Token 有效期以 gw-admin 签发时选择为准（支持 10 分钟～30 天）；长期 Token 保存后 App 每次连接自动换取 600s 短期会话，无需重复填写',
  'cfg.usernameLabel': '用户名',
  'cfg.usernamePh': '仅 dev_mode 网关放行',
  'cfg.passwordLabel': '密码',
  'cfg.otpLabel': 'OTP 动态码（可选，dev 网关开启二次认证时必填）',
  'cfg.otpPlaceholder': '6 位动态码',
  'cfg.resourceLabelFull': '资源 ID（resource_id）',
  'cfg.resourcePh': '如 ssh-jump01',
  'cfg.fetchListBtn': '获取列表',
  'cfg.testConnBtn': '测试连接',
  'cfg.saveBtn': '保存并进入终端',
  'cfg.tlsNote': '说明：网关 TLS 由系统证书库校验（easyssh.cn 为有效证书）；自签名网关请在网关侧配置有效证书。',
  'cfg.loggingIn': '…正在登录网关',
  'cfg.loginFetch': '…登录并拉取资源列表',
  'cfg.loginNoResources': '✔ 登录成功，但网关未返回任何资源',
  'cfg.loginResources': '✔ 登录成功，共 {0} 个资源，点击选用',
  'cfg.pastedToken': '✔ 已从剪贴板填入 Token（{0} 字符）',
  'cfg.needResourceId': '✘ 请填写资源 ID（gw-admin 签发结果中的 resource_id）',
  'cfg.needToken': '✘ 请填写 Token（gw-admin 签发）',
  'cfg.needUsername': '✘ 请填写用户名',
  'cfg.pickedResource': '已选资源：{0}',
  'cfg.openBrowserFail': '✘ 无法打开浏览器，请手动访问：{0}',
  'cfg.reissueTitle': '⚠ Token 已过期或无效',
  'cfg.reissueBody': '当前保存的长期 Token 已被网关拒绝（无效或已过期）。请打开 gw-admin 重新签发，粘贴新 Token 后点「测试连接」确认。',
  'cfg.reissueBtn': '打开 gw-admin 重新签发',
  'index.title': 'EasySSH 终端',
  /* ---- T1 SFTP 上传（easyssh-sftp-ppk worker 追加） ---- */
  'sftp.upload': '上传',
  'sftp.uploadDone': '上传完成',
  'sftp.localTitle': '本地上传',
  'sftp.localList': '列本地',
  'sftp.noLocal': '本地无文件（先下载）',
  'term.reconnectManualHint': ' — 服务恢复后请手动重连',
};

const EN: Dict = {
  'sftp.title': 'SFTP Files',
  'sftp.pathLabel': 'Path',
  'sftp.pathPlaceholder': 'Remote path, e.g. /etc',
  'sftp.ls': 'List',
  'sftp.download': 'Download',
  'sftp.empty': 'No entries (list a directory first)',
  'sftp.loading': '…loading',
  'sftp.done': 'Downloaded',
  'sftp.fail': 'failed',
  'sftp.notOpen': 'not connected',
  'sftp.savedTo': 'Saved to',
  'kh.title': 'Trusted hosts (known_hosts)',
  'kh.empty': 'No trusted hosts yet (fingerprints are captured on first successful connect)',
  'kh.delete': 'Delete',
  'kh.clear': 'Clear all',
  'kh.deleted': 'Deleted',
  'kh.cleared': 'All fingerprints cleared',

  /* ---- 存量文案 i18n 化推广 ---- */
  'common.connect': 'Connect',
  'common.disconnect': 'Disconnect',
  'common.reconnect': 'Reconnect',
  'common.configBtn': 'Config',
  'common.reissueBtn': 'Reissue',
  'common.gotIt': 'Got it',
  'common.optional': 'optional',
  'common.authMethod': 'Auth method',
  'common.manualClosed': 'Disconnected manually',
  'common.clipEmpty': '✘ Clipboard empty or not text',
  'common.clipReadFail': '✘ Failed to read clipboard: {0}',
  'term.readyDirect': 'Ready (H2 direct mode)',
  'term.readyGateway': 'Ready (H2 gateway tunnel mode)',
  'term.hostEmpty': 'Host is empty',
  'term.connMode': 'Connection',
  'term.direct': 'Direct',
  'term.gatewayTunnel': 'Gateway tunnel',
  'term.password': 'Password',
  'term.privateKey': 'Private key',
  'term.host': 'Host',
  'term.port': 'Port',
  'term.user': 'User',
  'term.passLabel': 'Password',
  'term.passphrase': 'Passphrase',
  'term.sshUser': 'SSH user',
  'term.sshPass': 'SSH password',
  'term.fingerprint': 'Fingerprint',
  'term.fpPlaceholder': 'SHA256:… (empty = capture and trust on first connect)',
  'term.pastePpkPh': 'Paste PuTTY PPK (v2/v3, passphrase-encrypted supported)',
  'term.pasteOpensshPh': 'Paste OpenSSH private key (ed25519/rsa)',
  'term.pasteClipKey': 'Paste {0} from clipboard',
  'term.connecting': 'Connecting {0} …',
  'term.connectedDirect': 'Connected · shell ready',
  'term.connectedGw': 'Connected · gateway tunnel {0} · shell ready',
  'term.reconnectAttemptFail': 'Reconnect attempt failed (backing off): {0}',
  'term.reconnected': 'Reconnected (attempt {0}) · shell rebuilt',
  'term.disconnected': 'Disconnected',
  'term.disconnectedWhy': 'Disconnected: {0}',
  'term.error': 'Error: {0}',
  'term.pastedKey': '✔ Key pasted from clipboard ({0} chars, detected {1})',
  'term.reconnectIn': 'Connection lost ({0}) · auto-reconnect in {1}s, attempt {2}/{3}',
  'term.reconnectFailed': 'Auto-reconnect failed ({0} attempts): {1}',
  'term.tunnelReady': 'Tunnel :{0} ready · russh auth {1}',
  'sftp.lsOkStatus': 'SFTP ✔ {0} · {1} items',
  'kh.saved': 'known_hosts saved: {0}',
  'kh.noneFirst': 'No known_hosts record: fingerprint will be captured and trusted on first connect',
  'gw.tunnelConnecting': 'Gateway tunnel {0}',
  'gw.cfgMissing': 'Gateway config missing: address/token/resource ID required',
  'gw.retryIn': 'Gateway connect failed, retry in {0}ms ({1}/{2})',
  'gw.unreachableExhausted': 'Gateway unreachable: {0}/{1} retries done, giving up',
  'gw.unreachableExhaustedWhy': 'Gateway unreachable: {0}/{1} retries done, giving up ({2})',
  'gw.attempt': 'Attempt {0}/{1}',
  'gw.reasonUnreachable': 'gateway unreachable',
  'gw.tokenInvalidHint': 'Token expired or invalid — reissue it at gw-admin and update the config',
  'gw.otpRequiredShort': 'Gateway requires OTP: fill it in on the config page and retry',
  'gw.otpRequiredFull': 'Gateway requires OTP second factor: enter the 6-digit code and retry',
  'gw.otpRequiredCfg': 'Gateway requires OTP second factor: enter the 6-digit code on the config page',
  'index.otpBanner': 'Gateway requires OTP second factor — go to the config page and enter the 6-digit code',
  'gw.cfgMissingSave': 'Config missing: save the gateway settings on the config page first',
  'gw.resourceMissing': 'Resource ID not configured',
  'gw.connectFail': 'Connect failed: {0}',
  'gw.connectException': 'connect exception: {0}',
  'gw.hintAuthPlaceholderDenied': 'Username/password login is not enabled: on production gateways issue a token at the gw-admin web console and choose Token (JWT)',
  'gw.hintAuthFailed': 'Authentication failed: check the token or username/password (HTTP 401/403)',
  'gw.hintResourceNotFound': 'Resource not found: check that the resource ID matches the gateway registration (HTTP 404)',
  'gw.hintUnreachable': 'Gateway connection failed: check the gateway address/port/network',
  'gw.hintUnknown': 'Unknown gateway error: check the gateway server logs',
  'gw.invalidAddrSuffix': ' (invalid address)',
  'gw.invalidAddr': 'Invalid gateway address',
  'gw.loginOk': 'Login successful',
  'gw.loginOkTtl': 'Login successful: short-term JWT valid for {0}s',
  'gw.loginNoTokenField': 'Login response missing the token field',
  'gw.resListHttp': 'Resource list request failed (HTTP {0})',
  'gw.resListFail': 'Failed to fetch the resource list: {0}',
  'cfg.title': 'EasySSH · Gateway config',
  'cfg.subtitle': 'The embedded terminal reaches SSH resources through the easyssh.cn gateway WSS tunnel; credentials are self-issued at the gw-admin web console',
  'gw.baseLabel': 'Gateway address',
  'cfg.authTokenBtn': 'Token (JWT) (recommended for production)',
  'cfg.authUserpassBtn': 'Username/password (dev gateway only)',
  'cfg.tokenLabel': 'Token (result of "issue token" in gw-admin)',
  'cfg.tokenPlaceholder': 'Paste the issued token (JWT)',
  'cfg.pasteTokenBtn': 'Paste token from clipboard',
  'cfg.tokenTtlNote': 'Token validity follows the choice made when issuing at gw-admin (10 minutes to 30 days); once the long-term token is saved, the app automatically exchanges it for a 600s short-term session on every connect — no re-entry needed',
  'cfg.usernameLabel': 'Username',
  'cfg.usernamePh': 'only allowed on dev_mode gateways',
  'cfg.passwordLabel': 'Password',
  'cfg.otpLabel': 'OTP code (optional; required when the dev gateway enables second-factor auth)',
  'cfg.otpPlaceholder': '6-digit code',
  'cfg.resourceLabelFull': 'Resource ID (resource_id)',
  'cfg.resourcePh': 'e.g. ssh-jump01',
  'cfg.fetchListBtn': 'Fetch list',
  'cfg.testConnBtn': 'Test connection',
  'cfg.saveBtn': 'Save and open terminal',
  'cfg.tlsNote': 'Note: gateway TLS is validated against the system certificate store (easyssh.cn has a valid certificate); for self-signed gateways, configure a valid certificate on the gateway side.',
  'cfg.loggingIn': '…logging in to the gateway',
  'cfg.loginFetch': '…logging in and fetching the resource list',
  'cfg.loginNoResources': '✔ Login successful, but the gateway returned no resources',
  'cfg.loginResources': '✔ Login successful, {0} resources — tap to select',
  'cfg.pastedToken': '✔ Token pasted from clipboard ({0} chars)',
  'cfg.needResourceId': '✘ Enter the resource ID (resource_id from the gw-admin issue result)',
  'cfg.needToken': '✘ Enter the token (issued by gw-admin)',
  'cfg.needUsername': '✘ Enter the username',
  'cfg.pickedResource': 'Selected resource: {0}',
  'cfg.openBrowserFail': '✘ Cannot open the browser; visit manually: {0}',
  'cfg.reissueTitle': '⚠ Token expired or invalid',
  'cfg.reissueBody': 'The saved long-term token was rejected by the gateway (invalid or expired). Reissue it on gw-admin, paste the new token, then tap "Test connection" to confirm.',
  'cfg.reissueBtn': 'Open gw-admin to reissue',
  'index.title': 'EasySSH Terminal',
  /* ---- T1 SFTP upload ---- */
  'sftp.upload': 'Upload',
  'sftp.uploadDone': 'Uploaded',
  'sftp.localTitle': 'Local upload',
  'sftp.localList': 'List local',
  'sftp.noLocal': 'No local files (download first)',
  'term.reconnectManualHint': ' — reconnect manually once the service is back',
};

const KO: Dict = {
  'sftp.title': 'SFTP 파일',
  'sftp.pathLabel': '경로',
  'sftp.pathPlaceholder': '원격 경로, 예: /etc',
  'sftp.ls': '목록 조회',
  'sftp.download': '다운로드',
  'sftp.empty': '항목 없음 (먼저 디렉터리를 조회하세요)',
  'sftp.loading': '…불러오는 중',
  'sftp.done': '다운로드 완료',
  'sftp.fail': '실패',
  'sftp.notOpen': '연결되지 않음',
  'sftp.savedTo': '다음에 저장됨: ',
  'kh.title': '신뢰한 호스트 (known_hosts)',
  'kh.empty': '신뢰한 호스트 없음 (첫 연결 성공 시 지문 자동 수집)',
  'kh.delete': '삭제',
  'kh.clear': '전체 지우기',
  'kh.deleted': '삭제됨',
  'kh.cleared': '전체 지문 삭제됨',

  /* ---- 存量文案 i18n 化推广 ---- */
  'common.connect': '연결',
  'common.disconnect': '연결 끊기',
  'common.reconnect': '재연결',
  'common.configBtn': '설정',
  'common.reissueBtn': '재발급',
  'common.gotIt': '확인',
  'common.optional': '선택',
  'common.authMethod': '인증 방식',
  'common.manualClosed': '수동으로 연결 끊김',
  'common.clipEmpty': '✘ 클립보드가 비어 있거나 텍스트가 아님',
  'common.clipReadFail': '✘ 클립보드 읽기 실패: {0}',
  'term.readyDirect': '대기 중 (H2 직접 연결 모드)',
  'term.readyGateway': '대기 중 (H2 게이트웨이 터널 모드)',
  'term.hostEmpty': '호스트가 비어 있음',
  'term.connMode': '연결 방식',
  'term.direct': '직접 연결',
  'term.gatewayTunnel': '게이트웨이 터널',
  'term.password': '비밀번호',
  'term.privateKey': '개인 키',
  'term.host': '호스트',
  'term.port': '포트',
  'term.user': '사용자',
  'term.passLabel': '비밀번호',
  'term.passphrase': '암호 문구',
  'term.sshUser': 'SSH 사용자',
  'term.sshPass': 'SSH 비밀번호',
  'term.fingerprint': '지문',
  'term.fpPlaceholder': 'SHA256:… (비워 두면 첫 연결 시 수집 후 신뢰)',
  'term.pastePpkPh': 'PuTTY PPK 내용 붙여넣기 (v2/v3, 비밀번호 암호화 지원)',
  'term.pasteOpensshPh': 'OpenSSH 개인 키 붙여넣기 (ed25519/rsa)',
  'term.pasteClipKey': '클립보드에서 {0} 붙여넣기',
  'term.connecting': '{0} 연결 중 …',
  'term.connectedDirect': '연결됨 · shell 준비 완료',
  'term.connectedGw': '연결됨 · 게이트웨이 터널 {0} · shell 준비 완료',
  'term.reconnectAttemptFail': '재연결 시도 실패 (백오프 진행): {0}',
  'term.reconnected': '재연결됨 ({0}회째) · shell 재구성 완료',
  'term.disconnected': '연결 끊김',
  'term.disconnectedWhy': '연결 끊김: {0}',
  'term.error': '오류: {0}',
  'term.pastedKey': '✔ 클립보드에서 키 붙여넣기 완료 ({0}자, 인식: {1})',
  'term.reconnectIn': '연결 끊김 ({0}) · {1}초 후 자동 재연결, {2}/{3}회',
  'term.reconnectFailed': '자동 재연결 실패 ({0}회 시도): {1}',
  'term.tunnelReady': '터널 :{0} 준비 · russh 인증 {1}',
  'sftp.lsOkStatus': 'SFTP ✔ {0} · {1}개',
  'kh.saved': 'known_hosts 저장됨: {0}',
  'kh.noneFirst': 'known_hosts 기록 없음: 첫 연결 시 지문을 수집하여 신뢰합니다',
  'gw.tunnelConnecting': '게이트웨이 터널 {0}',
  'gw.cfgMissing': '게이트웨이 설정 미완성: 주소/토큰/리소스 ID 필요',
  'gw.retryIn': '게이트웨이 연결 실패, {0}ms 후 재시도 ({1}/{2})',
  'gw.unreachableExhausted': '게이트웨이에 접근 불가: {0}/{1}회 재시도 후 중단',
  'gw.unreachableExhaustedWhy': '게이트웨이에 접근 불가: {0}/{1}회 재시도 후 중단 ({2})',
  'gw.attempt': '시도 {0}/{1}',
  'gw.reasonUnreachable': '게이트웨이 접근 불가',
  'gw.tokenInvalidHint': '토큰 만료 또는 무효 — gw-admin에서 재발급 후 설정을 갱신하세요',
  'gw.otpRequiredShort': '게이트웨이 OTP 요구: 설정 페이지에서 입력 후 재시도하세요',
  'gw.otpRequiredFull': '게이트웨이 OTP 2차 인증 요구: 6자리 코드 입력 후 재시도하세요',
  'gw.otpRequiredCfg': '게이트웨이 OTP 2차 인증 요구: 설정 페이지에서 6자리 코드를 입력하세요',
  'index.otpBanner': '게이트웨이 OTP 2차 인증 요구 — 설정 페이지에서 6자리 코드를 입력하세요',
  'gw.cfgMissingSave': '설정 없음: 먼저 설정 페이지에서 게이트웨이 파라미터를 저장하세요',
  'gw.resourceMissing': '리소스 ID 미설정',
  'gw.connectFail': '연결 실패: {0}',
  'gw.connectException': 'connect 예외: {0}',
  'gw.hintAuthPlaceholderDenied': '계정/비밀번호 로그인 미개방: 운영 게이트웨이는 공식 사이트 서비스 데스크 gw-admin에서 토큰을 발급받고 인증 방식에서 Token (JWT)을 선택하세요',
  'gw.hintAuthFailed': '인증 실패: 토큰 또는 계정/비밀번호를 확인하세요 (HTTP 401/403)',
  'gw.hintResourceNotFound': '리소스 없음: 리소스 ID가 게이트웨이 등록 정보와 일치하는지 확인하세요 (HTTP 404)',
  'gw.hintUnreachable': '게이트웨이 연결 실패: 게이트웨이 주소/포트/네트워크를 확인하세요',
  'gw.hintUnknown': '알 수 없는 게이트웨이 오류: 게이트웨이 서버 로그를 확인하세요',
  'gw.invalidAddrSuffix': ' (주소 무효)',
  'gw.invalidAddr': '게이트웨이 주소가 무효합니다',
  'gw.loginOk': '로그인 성공',
  'gw.loginOkTtl': '로그인 성공: 단기 JWT 유효 {0}초',
  'gw.loginNoTokenField': '로그인 응답에 token 필드 없음',
  'gw.resListHttp': '리소스 목록 요청 실패 (HTTP {0})',
  'gw.resListFail': '리소스 목록 가져오기 실패: {0}',
  'cfg.title': 'EasySSH · 게이트웨이 설정',
  'cfg.subtitle': '내장 터미널은 easyssh.cn 게이트웨이 WSS 터널로 SSH 리소스에 연결합니다; 자격 증명은 공식 사이트 서비스 데스크 gw-admin에서 셀프 발급',
  'gw.baseLabel': '게이트웨이 주소',
  'cfg.authTokenBtn': 'Token (JWT) (운영 환경 권장)',
  'cfg.authUserpassBtn': '계정/비밀번호 (dev 게이트웨이 전용)',
  'cfg.tokenLabel': '토큰 (gw-admin 「토큰 발급」 결과)',
  'cfg.tokenPlaceholder': '발급받은 토큰 (JWT) 붙여넣기',
  'cfg.pasteTokenBtn': '클립보드에서 토큰 붙여넣기',
  'cfg.tokenTtlNote': '토큰 유효기간은 gw-admin 발급 시 선택에 따릅니다 (10분~30일); 장기 토큰 저장 후 앱은 연결 시마다 자동으로 600초 단기 세션으로 교환하므로 다시 입력할 필요 없음',
  'cfg.usernameLabel': '사용자명',
  'cfg.usernamePh': 'dev_mode 게이트웨이만 허용',
  'cfg.passwordLabel': '비밀번호',
  'cfg.otpLabel': 'OTP 동적 코드 (선택, dev 게이트웨이 2차 인증 활성화 시 필수)',
  'cfg.otpPlaceholder': '6자리 코드',
  'cfg.resourceLabelFull': '리소스 ID (resource_id)',
  'cfg.resourcePh': '예: ssh-jump01',
  'cfg.fetchListBtn': '목록 가져오기',
  'cfg.testConnBtn': '연결 테스트',
  'cfg.saveBtn': '저장 후 터미널 열기',
  'cfg.tlsNote': '참고: 게이트웨이 TLS는 시스템 인증서 저장소로 검증합니다 (easyssh.cn은 유효한 인증서 보유); 자체 서명 게이트웨이는 게이트웨이 측에 유효한 인증서를 설정하세요.',
  'cfg.loggingIn': '…게이트웨이 로그인 중',
  'cfg.loginFetch': '…로그인 및 리소스 목록 가져오는 중',
  'cfg.loginNoResources': '✔ 로그인 성공, 그러나 게이트웨이가 반환한 리소스 없음',
  'cfg.loginResources': '✔ 로그인 성공, 리소스 {0}개 — 눌러서 선택',
  'cfg.pastedToken': '✔ 클립보드에서 토큰 붙여넣기 완료 ({0}자)',
  'cfg.needResourceId': '✘ 리소스 ID를 입력하세요 (gw-admin 발급 결과의 resource_id)',
  'cfg.needToken': '✘ 토큰을 입력하세요 (gw-admin 발급)',
  'cfg.needUsername': '✘ 사용자명을 입력하세요',
  'cfg.pickedResource': '선택한 리소스: {0}',
  'cfg.openBrowserFail': '✘ 브라우저를 열 수 없음, 직접 방문하세요: {0}',
  'cfg.reissueTitle': '⚠ 토큰 만료 또는 무효',
  'cfg.reissueBody': '저장된 장기 토큰이 게이트웨이에서 거부되었습니다 (무효 또는 만료). gw-admin에서 재발급한 뒤 새 토큰을 붙여넣고 「연결 테스트」로 확인하세요.',
  'cfg.reissueBtn': 'gw-admin 열어 재발급',
  'index.title': 'EasySSH 터미널',
  /* ---- T1 SFTP 업로드 ---- */
  'sftp.upload': '업로드',
  'sftp.uploadDone': '업로드 완료',
  'sftp.localTitle': '로컬 업로드',
  'sftp.localList': '로컬 목록',
  'sftp.noLocal': '로컬 파일 없음 (먼저 다운로드하세요)',
  'term.reconnectManualHint': ' — 서비스 복구 후 수동으로 재연결하세요',
};

const DICTS: Record<string, Dict> = {};
DICTS['zh'] = ZH;
DICTS['en'] = EN;
DICTS['ko'] = KO;

let cachedLang: Lang | null = null;

/** 系统语言 → 词条语言（zh/ko 前缀匹配，zh-TW/zh_Hant 归入 zh，其余回退 en） */
function detectLang(): Lang {
  if (cachedLang !== null) {
    return cachedLang;
  }
  let lang: Lang = 'en';
  try {
    const sys = i18n.System.getSystemLanguage();
    if (sys.startsWith('zh')) {
      lang = 'zh';
    } else if (sys.startsWith('ko')) {
      lang = 'ko';
    }
  } catch (e) {
    hilog.warn(0, TAG, 'getSystemLanguage failed: %{public}s', (e as Error).message);
  }
  cachedLang = lang;
  return lang;
}

/** 取词条；未知键回退 zh 词条（开发期可见，避免 UI 空白） */
export function t(key: string): string {
  const lang = detectLang();
  const d = DICTS[lang];
  if (d !== undefined && d[key] !== undefined) {
    return d[key];
  }
  const z = DICTS['zh'];
  return z[key] !== undefined ? z[key] : key;
}

/** 当前语言（zh/en/ko，进程缓存）——rawfile Web 层经 UiLangProxy(javaScriptProxy)
 *  同步获取，保证 ArkTS 与 xterm Web 页文案同语言（T1 Web 层 i18n）。 */
export function getLang(): string {
  return detectLang();
}

/** 模板词条：位置占位替换（如 tf('term.reconnected', [String(2)])），模板中 {0}..{n}
 *  按调用方数组顺序替换，未提供的占位符原样保留；未知键同 t() 回退。
 *  （ArkTS 严格模式拒绝内联对象字面量实参，故用 string[] 而非 Record 命名参数。） */
export function tf(key: string, params: string[]): string {
  let s = t(key);
  for (let i = 0; i < params.length; i++) {
    const ph = `{${i}}`;
    if (s.indexOf(ph) >= 0) {
      s = s.split(ph).join(params[i]);
    }
  }
  return s;
}
