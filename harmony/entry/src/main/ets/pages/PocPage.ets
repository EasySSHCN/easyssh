import bridge from 'libeasyssh_napi.so';
import { hilog } from '@kit.PerformanceAnalysisKit';

const TAG: string = 'easyssh-poc';

/**
 * H2 原生桥 POC 测试页（不改动业务页面 Index/Config）。
 * 通过 hdc shell aa start -a EntryAbility -b cn.easyssh.app --ps poc 1 打开。
 * 进入页面自动依次执行 version() → ssh_probe → ssh_handshake，结果同时写入
 * hilog（tag: easyssh-poc）供 hdc 自动化采集。
 */
@Entry
@Component
struct PocPage {
  @State versionText: string = '(pending)';
  @State probeText: string = '(pending)';
  @State handshakeText: string = '(pending)';

  private runVersion(): void {
    try {
      hilog.info(0, TAG, 'exports: %{public}s', JSON.stringify(Object.keys(bridge)));
      this.versionText = bridge.version();
      hilog.info(0, TAG, 'RESULT version: %{public}s', this.versionText);
    } catch (e) {
      const err = e as Error;
      this.versionText = 'THROW: ' + err.name + ': ' + err.message;
      hilog.error(0, TAG, 'RESULT version threw: %{public}s | %{public}s', err.name, err.message);
    }
  }

  private targetHost(): string {
    const v = AppStorage.get<string>('pocHost');
    return (v && v.length > 0) ? v : 'la.trae.show';
  }

  private targetPort(): number {
    const v = AppStorage.get<string>('pocPort');
    const n = v ? parseInt(v) : NaN;
    return Number.isFinite(n) ? n : 22;
  }

  private runProbe(): void {
    const host = this.targetHost();
    const port = this.targetPort();
    this.probeText = `running ${host}:${port}...`;
    try {
      this.probeText = bridge.sshProbe(host, port);
      hilog.info(0, TAG, 'RESULT probe %s:%d: %{public}s', host, port, this.probeText);
    } catch (e) {
      const err = e as Error;
      this.probeText = 'THROW: ' + err.name + ': ' + err.message;
      hilog.error(0, TAG, 'RESULT probe threw: %{public}s | %{public}s', err.name, err.message);
    }
  }

  private runHandshake(): void {
    const host = this.targetHost();
    const port = this.targetPort();
    this.handshakeText = `running ${host}:${port}...`;
    try {
      bridge.sshHandshake(host, port)
        .then((r: string) => {
          this.handshakeText = r;
          hilog.info(0, TAG, 'RESULT handshake %s:%d: %{public}s', host, port, r);
        })
        .catch((e: Error) => {
          this.handshakeText = 'ERR: ' + JSON.stringify(e);
          hilog.error(0, TAG, 'RESULT handshake err: %{public}s | %{public}s', (e as Error).name, (e as Error).message);
        });
    } catch (e) {
      const err = e as Error;
      this.handshakeText = 'THROW: ' + err.name + ': ' + err.message;
      hilog.error(0, TAG, 'RESULT handshake threw: %{public}s | %{public}s', err.name, err.message);
    }
  }

  aboutToAppear(): void {
    // 等首帧渲染完成后自动执行，避免同步探测卡首帧
    setTimeout(() => {
      this.runVersion();
      this.runProbe();
      this.runHandshake();
    }, 500);
  }

  build() {
    Column({ space: 14 }) {
      Text('EasySSH H2 Native Bridge POC')
        .fontSize(20)
        .fontWeight(FontWeight.Bold)

      Button('re-run version()')
        .width('90%')
        .onClick(() => this.runVersion())
      Text('version: ' + this.versionText).fontSize(13)

      Button('re-run ssh_probe(la.trae.show:22)')
        .width('90%')
        .onClick(() => this.runProbe())
      Text('probe: ' + this.probeText).fontSize(13)

      Button('re-run ssh_handshake(la.trae.show:22)')
        .width('90%')
        .onClick(() => this.runHandshake())
      Text('handshake: ' + this.handshakeText).fontSize(13)
    }
    .width('100%')
    .height('100%')
    .padding(16)
    .alignItems(HorizontalAlign.Center)
  }
}
