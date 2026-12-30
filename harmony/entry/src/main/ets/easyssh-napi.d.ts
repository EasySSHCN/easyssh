declare module 'libeasyssh_napi.so' {
  // napi-ohos 命名约定：Rust snake_case 导出为 camelCase
  // SshSession：W3 最小交互终端数据面（连接/pty shell/读写/缩放/断开）
  // onData TSFN 消息协议（String）：
  //   "d:<base64>"      终端输出字节（base64，字节无损）
  //   "s:open"          pty+shell 已建立
  //   "s:exit:<code>"   远端 exit status
  //   "s:error:<原因>"   通道级错误
  //   "s:closed:<原因>"  通道/连接关闭
  export class SshSession {
    shell(cols: number | undefined, rows: number | undefined,
      onData: (err: Error | null, msg: string) => void): void;
    write(data: string): void;
    resize(cols: number, rows: number): void;
    disconnect(reason: string | undefined): void;
  }

  /** sshConnectViaGateway 返回：网关模式 loopback 隧道 */
  export interface GatewayTunnel {
    localPort: number;
    status: string;
  }

  const bridge: {
    version(): string;
    sshProbe(host: string, port: number): string;
    sshHandshake(host: string, port: number): Promise<string>;
    /** W1/W2 加固版连接：
     *  - hostFingerprint：可选 "SHA256:xxxx"（OpenSSH 口径）；空=首次连接采集并信任，
     *    不符时抛 "HOST_KEY_MISMATCH|..."（known_hosts MITM 防护）
     *  - privateKeyText：可选私钥文本——OpenSSH PEM（ed25519/rsa，keyPassphrase 可选）
     *    或 PuTTY PPK v2/v3 文本（自动识别）；非空则公钥认证（AUTH_PUBLICKEY_REJECTED /
     *    KEY_DECODE 错误分类） */
    sshConnect(host: string, port: number | undefined, username: string,
      password: string, timeoutMs: number | undefined,
      hostFingerprint: string | undefined | null,
      privateKeyText: string | undefined | null,
      keyPassphrase: string | undefined | null): Promise<SshSession>;
    /** 最近一次握手采集到的 host key 指纹（"SHA256:xxxx"），首次连接后采集落盘用 */
    sshLastHostFingerprint(): string | null;
    /** 2.3 网关模式：登录(longToken→600s JWT) + WSS /tunnel/<rid> + 本地 TCP listener 双向泵。
     *  sshPassword/sshKey 至少一个非空（口令或私钥认证，隧道后 russh 阶段消费）。
     *  失败错误消息带 GW_* 前缀分类（GW_AUTH_DENIED=token 无效立即停止重连 等）。 */
    sshConnectViaGateway(gatewayBase: string, longToken: string, resourceId: string,
      sshUser: string, sshPassword: string, timeoutMs: number | undefined,
      sshKey: string | undefined | null): Promise<GatewayTunnel>;
    /** E4 SFTP：列远端目录 → JSON 数组文本 [{name,isDir,size,mtime}] */
    sftpLs(session: SshSession, remotePath: string): Promise<string>;
    /** E4 SFTP：下载远端文件（流式，maxBytes 默认 16MB）→ 本地字节数 */
    sftpDownload(session: SshSession, remotePath: string, localPath: string,
      maxBytes: number | undefined): Promise<number>;
    /** T1 SFTP：上传本地文件到远端路径（流式分块，maxBytes 默认 16MB）→ 上传字节数 */
    sftpUpload(session: SshSession, remotePath: string, localPath: string,
      maxBytes: number | undefined): Promise<number>;
    /** C-01 SFTP：流式下载（大文件通道，上限 8GiB）+ 断点续传 + 进度 + 取消。
     *  - transferId：取消/暂停句柄（配 sftpTransferCancel）
     *  - resume=true：按 `<local>.part` 现有长度续传
     *  - onProgress 消息："p:<已传字节>:<总字节>"（含续传起点；总字节 0=未知）
     *  → JSON {bytes,total,resumedFrom,path}
     *  被取消时抛 "TRANSFER_CANCELED: ..." 且 `.part` 保留待续传 */
    sftpDownloadResumable(session: SshSession, transferId: string, remotePath: string,
      localPath: string, maxBytes: number | undefined, resume: boolean | undefined,
      onProgress: (err: Error | null, msg: string) => void): Promise<string>;
    /** C-01 SFTP：流式上传（同下载协议；远端已有长度 < 本地时从该偏移续写） */
    sftpUploadResumable(session: SshSession, transferId: string, remotePath: string,
      localPath: string, maxBytes: number | undefined, resume: boolean | undefined,
      onProgress: (err: Error | null, msg: string) => void): Promise<string>;
    /** C-01：置位取消旗标（下载保留 .part、上传保留远端已写部分，均可续传） */
    sftpTransferCancel(transferId: string): boolean;
    /** C-02 主密码（Argon2id wrap:v3，与桌面同源）：首次设置 → 返回 wrap 串（存 preferences） */
    masterpwInit(password: string): string;
    /** C-02：主密码解锁（口令正确返回 true 并缓存 DEK） */
    masterpwUnlock(wrap: string, password: string): boolean;
    /** C-02：用已解锁 DEK 以 PIN 再包一层 → wrap 串（存 securestore lock.pin.wrap） */
    masterpwWrapWith(password: string): string;
    /** C-02：用 PIN 解 wrap（派生同一 DEK） */
    masterpwUnlockWith(wrap: string, password: string): boolean;
    /** C-02：改主密码 → 新 wrap 串 */
    masterpwChange(oldWrap: string, oldPassword: string, newPassword: string): string;
    /** C-02：导入 DEK（base64，生物识别/设备密钥库路径） */
    masterpwImport(dekB64: string): boolean;
    /** C-02：导出 DEK（base64，仅已解锁可用） */
    masterpwExportDek(): string;
    /** C-02：进程内是否已解锁 */
    masterpwIsUnlocked(): boolean;
    /** C-02：锁回并清零 DEK */
    masterpwLock(): void;
    /** OTA（鸿蒙自建 OTA，清单格式与安卓 ad-ota 同构）：拉 manifest 验 Ed25519 签名 →
     *  比对本机 versionName/versionCode → 返回 JSON：
     *  {updateAvailable,currentVersion,currentVersionCode,version,versionCode,url,sha256,
     *   notes,releaseDate,size,filename,pubkeyFingerprint}
     *  - curVersion/curVersionCode 缺省：回落到 bridgeMod.version() 解析 / 0
     *  - pubkeyB64：仅内嵌公钥（ota.rs OTA_PUBKEY_B64）为空时生效，联调自测用
     *  错误前缀 OTA_ARG / OTA_NET / OTA_VERIFY */
    otaCheck(manifestUrl: string, curVersion: string | undefined,
      curVersionCode: number | undefined, pubkeyB64: string | undefined): Promise<string>;
    /** 统一 mobile 清单（easymobile-ota-v1）检查：GET manifest + `.sig`，先验签原始字节再解析，
     *  返回 JSON {ok,updateAvailable,rolloutExcluded,reason,...,signatureVerified,pubkeyFingerprint,fetchedAt}。
     *  - curVersion/curVersionCode 缺省：回落 bridgeMod.version() 解析 / 0
     *  - installId 仅用于灰度分桶（不回传）；channel 仅 stable/beta；apiVersion 为设备 sdkApiVersion
     *  错误前缀 OTA_ARG / OTA_NET / OTA_FORMAT / OTA_SIG / OTA_VERSION */
    otaCheckMobile(manifestUrl: string, curVersion: string | undefined,
      curVersionCode: number | undefined, installId: string, channel: string,
      apiVersion: number): Promise<string>;
    /** OTA：下载 HAP 到 {baseDir}/ota/（ArkTS 传 ctx.filesDir），流式 SHA256 校验，
     *  失败清理临时文件 → 返回本地绝对路径。
     *  onProgress 消息："p:<已收字节>:<总字节>"（总字节未知为 0） */
    otaDownload(url: string, sha256: string, filename: string, baseDir: string,
      onProgress: (err: Error | null, msg: string) => void): Promise<string>;
  };
  export default bridge;
}
