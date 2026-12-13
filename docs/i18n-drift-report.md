# 手机端 i18n 漂移报告（构建期生成）

> 生成工具：`tools/gen-mobile-i18n.mjs --report`（只读三处词典 + 生成物/报告，不修改任何源文件）
> 生成日期：2026-12-11　唯一事实来源：`ui/assets/i18n-dict.js`
> 相关文档：`docs/mobile-ui-design.md` §5.4（四语硬需求）、§5.5（长度适配硬性验收）

## 0. 对齐口径（先看这段，否则数字会误读）

| 事实 | 说明 |
|---|---|
| 桌面键 = 简体中文原文 | `dict['zh-TW'] / 'en' / 'ko'` 以简体原文为键、值为译文；无符号 id、无 `zh-CN` 段（键自身即 zh-CN） |
| 手机键 = 符号 id | 鸿蒙 `mobile.hostList.title`；安卓 `host_title`（`<string name="…">`） |
| 对齐方式 | 内容锚点：手机 id 的 zh 值归一化后 == 桌面某条原文 → 建立 id↔原文 |
| 门禁 A | 平台内四语 key 集合一致（§5.4 要求构建期报错） |
| 门禁 B | 已对齐锚点的译文完整：key 缺失，或 en/ko 仍是中文（漏译） |
| 不阻断项 | 桌面未分配 id 的原文（手机功能子集 + 移动端措辞改写，非漏译）、mobile-only id |

## 1. 四语 key 数量对比

| 语言 | 桌面 key 数 | 鸿蒙 key 数（运行时有效） | 安卓 key 数 | 已对齐锚点 | 缺失数（锚点内） | mobile-only 数 |
|---|---|---|---|---|---|---|
| zh-CN | 860 | 517 | 306 | 180 | 0 | 405 + 238 |
| zh-TW | 835 | 517 | 306 | 180 | 0 | — |
| en | 860 | 517 | 306 | 180 | 0 | — |
| ko | 835 | 517 | 306 | 180 | 0 | — |

- 鸿蒙运行时有效词典由三部分拼成：zh-CN: 段 ZH=239 +PageDict→471 +尾部追加→517；zh-TW: 段 TW=483 +PageDict→483 +尾部追加→517；en: 段 EN=239 +PageDict→471 +尾部追加→517；ko: 段 KO=239 +PageDict→471 +尾部追加→517
- 安卓四目录 key 集合与 `values/` 完全一致（306/306/306/306）。
- mobile-only：鸿蒙 405 条、安卓 238 条，均为手机页面专属词条（桌面无对应原文），允许。

## 2. zh-TW 来源声明（不造假翻译）

- 桌面 `i18n-dict.js` **存在** `zh-TW` 段：835 条（本次实测，未走 tw→zh 回退）。
- 但桌面 `en` 段 860 条，其中 **25 条没有 zh-TW / ko 译文**（英文独有，多为端口敲门/SPA 相关），清单见 §3。
- zh-TW 取值优先级（生成器实现）：手机端 TW 段 → overrides → 桌面 zh-TW 段 → 该 id 的 zh-CN（回落链，明确标注为回退而非翻译）。
- **本次无任何机器翻译注入**：报告中出现的每个 TW 值都能追到上述四个来源之一。

## 3. 桌面端内部漂移（en / zh-TW / ko 不一致）

| 语言 | key 数 | 缺（桌面 zh 有、该语无） | 多（该语有、桌面 zh 无） | 判定 |
|---|---|---|---|---|
| zh-TW | 835 | 25 | 0 | 不一致 |
| en | 860 | 0 | 0 | 一致 |
| ko | 835 | 25 | 0 | 不一致 |

<details><summary>英文独有 25 条（zh-TW / ko 待补）</summary>

- `端口敲门 / 前置命令（可选）` → Port knocking / pre-connect command (optional)
- `启用端口敲门` → Enable port knocking
- `敲门类型` → Knock type
- `序列敲门(knockd)` → Sequence knock (knockd)
- `单包授权 SPA(fwknop)` → Single Packet Authorization SPA (fwknop)
- `敲门端口序列(逗号分隔)` → Knock port sequence (comma separated)
- `协议` → Protocol
- `序列超时(秒)` → Sequence timeout (s)
- `包间隔(毫秒)` → Packet interval (ms)
- `SPA 端口` → SPA port
- `开门端口` → Ports to open
- `开门保持(秒)` → Keep open (s)
- `加密密钥` → Encryption key
- `HMAC 密钥` → HMAC key
- `生成密钥对` → Generate key pair
- `生成随机 32 字节 base64 密钥对(等价 fwknop --key-gen)` → Generate random 32-byte base64 key pair (equivalent to fwknop --key-gen)
- `密钥加密保存(与密码同级),服务器端需使用相同 SPA 包格式` → Keys are stored encrypted (same level as passwords); the server must use the same SPA packet format
- `从 knockd.conf 导入` → Import from knockd.conf
- `粘贴 knockd.conf 片段,自动解析 sequence / seq_timeout` → Paste a knockd.conf snippet to auto-parse sequence / seq_timeout
- `解析并填充` → Parse & fill
- `连接前本地命令(preConnectCommand,15秒超时,退出0=成功)` → Local pre-connect command (preConnectCommand, 15s timeout, exit 0 = success)
- `命令按空白与引号分词后以参数数组直接执行,不经 shell 拼接(无管道/重定向语义);失败将中止连接。` → The command is split by whitespace/quotes into an argv array and executed directly — never through a shell (no pipe/redirection semantics); failure aborts the connection.
- `未解析到 sequence 端口序列,请检查格式` → No sequence ports parsed, check the format
- `未敲门` → Not knocked
- `敲门中… ` → Knocking… 

</details>

## 4. 手机端内部一致性（门禁 A）

| 平台 | 语言 | key 数 | 缺 | 多 | 判定 |
|---|---|---|---|---|---|
| harmony | zh-TW | 517 | 0 | 0 | PASS |
| harmony | en | 517 | 0 | 0 | PASS |
| harmony | ko | 517 | 0 | 0 | PASS |
| android | zh-TW | 306 | 0 | 0 | PASS |
| android | en | 306 | 0 | 0 | PASS |
| android | ko | 306 | 0 | 0 | PASS |

- 结论：鸿蒙 4×483、安卓 4×287 四语 key 集合完全一致，门禁 A PASS。

## 5. 锚点内缺译清单（门禁 B）

- 已对齐锚点 180 条，三语（zh-TW / en / ko）逐条存在且 en/ko 无中文残留 → **门禁 B PASS**。

## 5b. 同一原文的桌面/手机译文不一致（术语一致性，WARN 级）

对齐锚点 180 个中，同一句简体原文在桌面与手机用了不同译法的共 **107** 处（zh-TW 35 · en 39 · ko 33）。
两边都是可读译法（大小写/空格、繁简用词、缩写与全称），不阻断；但**同一产品同一句原文给两种译法**属于术语一致性问题，建议按 §5.4「词典同源」收敛到桌面口径或反向统一到手机口径（择一，写进 overrides）。

| 平台 | 语言 | id | 原文 | 桌面译法 | 手机译法 |
|---|---|---|---|---|---|
| harmony | en | `sftp.fail` | 失败 | Failed | failed |
| harmony | ko | `kh.deleted` | 已删除 | 삭제되었습니다 | 삭제됨 |
| harmony | zh-TW | `common.authMethod` | 认证方式 | 認證方式 | 驗證方式 |
| harmony | en | `common.authMethod` | 认证方式 | Authentication | Auth method |
| harmony | en | `term.direct` | 直连 | direct | Direct |
| harmony | zh-TW | `gw.baseLabel` | 网关地址 | 閘道地址 | 閘道位址 |
| harmony | ko | `cfg.usernameLabel` | 用户名 | 사용자 이름 | 사용자명 |
| harmony | en | `cfg.testConnBtn` | 测试连接 | Test Connection | Test connection |
| harmony | en | `mobile.tab.hosts` | 主机 | Host | Hosts |
| harmony | zh-TW | `mobile.hostList.searchPh` | 搜索主机/名称/备注 | 搜尋主機/名稱/備註 | 搜尋主機 / 名稱 / 備註 |
| harmony | en | `mobile.hostList.searchPh` | 搜索主机/名称/备注 | Search host/name/note | Search hosts / names / notes |
| harmony | ko | `mobile.hostList.searchPh` | 搜索主机/名称/备注 | 호스트/이름/메모 검색 | 호스트 / 이름 / 메모 검색 |
| harmony | zh-TW | `mobile.hostList.stReconn` | 重连中  | 重連中  | 重新連線中 |
| harmony | en | `mobile.hostList.stReconn` | 重连中  | Reconnecting  | Reconnecting |
| harmony | ko | `mobile.hostList.stReconn` | 重连中  | 재연결 중  | 재연결 중 |
| harmony | zh-TW | `mobile.hostEdit.newTitle` | 新建连接 | 新建連線 | 新增連線 |
| harmony | ko | `mobile.hostEdit.fUser` | 用户名 | 사용자 이름 | 사용자명 |
| harmony | en | `mobile.hostEdit.notePh` | 选填 | Optional | optional |
| harmony | ko | `mobile.hostEdit.notePh` | 选填 | 선택 입력 | 선택 |
| harmony | en | `mobile.hostEdit.gwDirect` | 直连 | direct | Direct |
| harmony | en | `mobile.hostEdit.btnTest` | 测试连接 | Test Connection | Test connection |
| harmony | zh-TW | `mobile.sftp.loading` | 加载中... | 載入中... | 載入中… |
| harmony | en | `mobile.sftp.loading` | 加载中... | Loading... | Loading… |
| harmony | ko | `mobile.sftp.loading` | 加载中... | 불러오는 중... | 불러오는 중… |
| harmony | zh-TW | `mobile.sftp.actMkdir` | 新建目录 | 新建目錄 | 新增資料夾 |
| harmony | en | `mobile.sftp.actMkdir` | 新建目录 | New directory | New folder |
| harmony | ko | `mobile.sftp.actMkdir` | 新建目录 | 새 디렉터리 | 새 폴더 |
| harmony | zh-TW | `mobile.sftp.actProps` | 属性… | 內容… | 內容 |
| harmony | en | `mobile.sftp.actProps` | 属性… | Properties… | Properties |
| harmony | ko | `mobile.sftp.actProps` | 属性… | 속성… | 속성 |
| harmony | zh-TW | `mobile.sftp.mkdirTitle` | 新建目录 | 新建目錄 | 新增資料夾 |
| harmony | en | `mobile.sftp.mkdirTitle` | 新建目录 | New directory | New folder |
| harmony | ko | `mobile.sftp.mkdirTitle` | 新建目录 | 새 디렉터리 | 새 폴더 |
| harmony | zh-TW | `mobile.sftp.propsTitle` | 属性… | 內容… | 內容 |
| harmony | en | `mobile.sftp.propsTitle` | 属性… | Properties… | Properties |
| harmony | ko | `mobile.sftp.propsTitle` | 属性… | 속성… | 속성 |
| harmony | zh-TW | `mobile.sftp.propsTypeFile` |  · 文件  |  · 檔案  | 檔案 |
| harmony | en | `mobile.sftp.propsTypeFile` |  · 文件  |  · files  | File |
| harmony | ko | `mobile.sftp.propsTypeFile` |  · 文件  |  · 파일  | 파일 |
| harmony | ko | `mobile.sftp.toastLocalDeleted` | 已删除 | 삭제되었습니다 | 삭제됨 |
| … | … | 其余 67 条 | | | |

## 6. 桌面有、手机未分配 id（信息项，不阻断）

共 **782** 条（桌面 860 条原文 − 已被手机锚点覆盖 78 条）。
原因：手机 UI 是桌面的功能子集，且手机词条按移动端措辞重写（非直译），内容锚点对不上不代表漏译；不阻断，也不写入 id 词典（避免伪造 id）。
完整机器可读清单：`build/gen/i18n-mobile/desktop-unmapped.json`。

<details><summary>预览前 50 条</summary>

- 扫码到手机…
- 扫码到手机
- 选择要发送的会话:
- 包含密码(口令加密携带,建议仅临时使用)
- 刷新二维码
- 有效期
- 秒
- 二维码已过期,请点击刷新
- 请至少勾选一个会话
- 配对码(8 组,口头输入到手机端):
- 二维码加密承载所选会话(主机/端口/用户名/备注/分组/颜色);密码默认不包含。手机端扫码并输入配对码即可导入,有效期 120 秒,过期请刷新。
- 网关（可选）
- 启用网关
- 跳过自签证书校验
- ⚠ 仅限内网使用:跳过校验存在中间人攻击风险
- 沿用连接凭据
- 网关用户名
- 网关密码
- 备用网关
- (主网关不可达时按顺序尝试)
- ＋ 添加备用网关
- 添加备用网关(主网关不可达时按顺序尝试)
- 检测网关连通性
- 检测网关连通性(显示绿/红与延迟)
- 正在检测网关连通性…
- 请先填写网关地址
- 网关动态验证码
- 网关要求双因子验证,请输入 6 位动态验证码(OTP)后继续。
- 确定并重试
- 请输入 6 位数字验证码
- 已取消网关 OTP 验证,连接中止。
- 外部
- 导入外部会话
- Xshell(自动读取本机 会话管理器 .xsh)
- PuTTY(自动读取注册表会话)
- Termius(选择其导出的 JSON 文件)
- OpenSSH config(选择 config 文件)
- 导入的会话不含密码/私钥口令,连接时需重新输入;与现有会话 主机+端口+用户名 相同的自动跳过。
- 设置已保存
- (编码对新连接生效)
- ;会话日志对新连接生效
- 请先连接一个会话再使用查找
- 查找插件不可用
- 已复制选中内容
- 无法读取剪贴板,请改用 Ctrl+Shift+V 粘贴
- 请先连接一个会话
- 当前连接已断开,按回车重连后再用快捷命令
- 当前连接已断开,先连上服务器再配置端口转发
- 请先连接一个会话再打开 SFTP
- 当前连接已断开,按回车重连后再用 SFTP

</details>

## 7. 高风险长度 TOP20（§5.5 口径：en 或 ko 长度 > zh×1.8）

统计口径与 `scripts/_len-audit.mjs` 一致：占位符 `{0}..{n}` 折算 1 字符；zh 基线取桌面中文原文长度；只取 zh ≥ 5 的真截断风险项。
桌面口径超阈值共 742 条（含 zh≤4 的短基线虚高 226 条），下表取 zh≥5 的前 20。
> 参考：同一口径跑手机端鸿蒙词典（483 词条），超阈值 426 条、其中 zh≥5 209 条，与 `docs/i18n-risk-list.md` 的 458-key 口径同源可比。
> 桌面口径偏高的原因：桌面词条含大量长句 tooltip（中→英文本就 2~5 倍），手机端是短标签改写，真实截断风险以手机口径为准。

| # | key | zh | en | ko | en/zh | ko/zh |
|---|---|---|---|---|---|---|
| 1 | `重启应用后生效` | 7 | 37 | 10 | 5.29 | 1.43 |
| 2 | `不信任则立即断开该连接,且不保存指纹。` | 19 | 100 | 34 | 5.26 | 1.79 |
| 3 | `跳过自签证书校验` | 8 | 41 | 17 | 5.13 | 2.13 |
| 4 | `沿用连接凭据` | 6 | 30 | 11 | 5.00 | 1.83 |
| 5 | `耗资源进程` | 5 | 24 | 14 | 4.80 | 2.80 |
| 6 | `已清除:该会话恢复直连` | 11 | 51 | 22 | 4.64 | 2.00 |
| 7 | `关闭主密码` | 5 | 23 | 13 | 4.60 | 2.60 |
| 8 | `当前主密码` | 5 | 23 | 11 | 4.60 | 2.20 |
| 9 | `松开鼠标上传到当前目录` | 11 | 50 | 23 | 4.55 | 2.09 |
| 10 | `确认新主密码` | 6 | 27 | 13 | 4.50 | 2.17 |
| 11 | `主密码保护:` | 6 | 27 | 12 | 4.50 | 2.00 |
| 12 | `服务器指纹确认` | 7 | 31 | 8 | 4.43 | 1.14 |
| 13 | `启用主密码` | 5 | 22 | 12 | 4.40 | 2.40 |
| 14 | `更改主密码` | 5 | 22 | 11 | 4.40 | 2.20 |
| 15 | `从断点续传` | 5 | 22 | 6 | 4.40 | 1.20 |
| 16 | `更新指纹并连接` | 7 | 30 | 12 | 4.29 | 1.71 |
| 17 | `动态转发无需设置` | 8 | 34 | 17 | 4.25 | 2.13 |
| 18 | `点击「完成升级」自动替换重启` | 14 | 59 | 31 | 4.21 | 2.21 |
| 19 | `发现新版本` | 5 | 21 | 7 | 4.20 | 1.40 |
| 20 | `取消并断开` | 5 | 21 | 10 | 4.20 | 2.00 |

## 8. 结论

- 门禁 A（手机端四语 key 集合）：PASS
- 门禁 B（锚点内四语译文完整）：PASS
- 桌面端内部 drift：en 860 / zh-TW 835 / ko 835，英文独有 25 条待补 TW/KO（归属桌面端，不计入手机门禁）。
- 生成物入口：`node tools/gen-mobile-i18n.mjs --write`（幂等，可重复跑）。
