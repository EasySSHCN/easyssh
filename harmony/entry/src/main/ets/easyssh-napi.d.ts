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
  };
  export default bridge;
}
