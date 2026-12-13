# -*- coding: utf-8 -*-
"""E6 扫码接力：HostList 顶栏加「⛶ 接力」入口 + 弹层（扫码/粘贴 → 解析 → 保存并连接）。"""
import io, os

p = os.path.join(r"B:\Users\ZhenAn\Documents\deepseek-harness\default-workspace\EasySSH",
                 r"harmony\entry\src\main\ets\pages\HostList.ets")
src = io.open(p, encoding="utf-8").read()
orig = src

# 1) 导入
old_imp = "import { addTermSession } from './TerminalPage';"
new_imp = ("import { addTermSession } from './TerminalPage';\n"
           "import { parseHandoff, HandoffDraft } from '../common/handoff';\n"
           "import { scanBarcode } from '@kit.ScanKit';")
if old_imp in src and "parseHandoff" not in src:
    src = src.replace(old_imp, new_imp, 1)

# 2) State + 方法（放在 hosts 声明之后）
anchor_state = "  @State hosts: HostRecord[] = [];"
add_state = """  @State hosts: HostRecord[] = [];
  /** E6 扫码接力：弹层开关、粘贴内容、解析结果/错误 */
  @State handoffOpen: boolean = false;
  @State handoffText: string = '';
  @State handoffMsg: string = '';
  @State handoffName: string = '';
  @State handoffHost: string = '';
  @State handoffPort: string = '';
  @State handoffUser: string = '';
  @State handoffFp: string = '';"""
if anchor_state in src:
    src = src.replace(anchor_state, add_state, 1)

# 3) 解析/保存方法（插在 struct 内第一个 private 方法前；用 onEdit 之后定位）
anchor_m = "  @State handoffFp: string = '';"
methods = """
  /** E6：解析 URI 并回填预览 */
  private applyHandoff(uri: string): void {
    const r: HandoffDraft | string = parseHandoff(uri);
    if (typeof r === 'string') {
      this.handoffMsg = `✘ ${r}`;
      return;
    }
    this.handoffName = r.name;
    this.handoffHost = r.host;
    this.handoffPort = `${r.port}`;
    this.handoffUser = r.user;
    this.handoffFp = r.fingerprint;
    this.handoffMsg = r.hasToken
      ? '✔ 已解析（含一次性 token，不入库）'
      : '✔ 已解析';
  }

  /** E6：调系统扫码（ScanKit），成功后解析 */
  private scanHandoff(): void {
    try {
      scanBarcode.startScanForResult(getContext(this) as common.UIAbilityContext,
        (err: BusinessError, data: scanBarcode.ScanResult) => {
          if (err) {
            this.handoffMsg = `✘ scan: ${err.message}`;
            return;
          }
          const txt: string = data.originalValue ?? '';
          this.handoffText = txt;
          this.applyHandoff(txt);
        });
    } catch (e) {
      this.handoffMsg = `✘ scan: ${(e as Error).message}`;
    }
  }

  /** E6：保存为会话（不写任何凭据，凭据仍由用户首次连接时输入） */
  private saveHandoff(): void {
    if (this.handoffHost.length === 0) {
      this.handoffMsg = '✘ 主机为空';
      return;
    }
    const rec: HostRecord = newTemplate();
    const id = `host_${Date.now()}`;
    rec.id = id;
    rec.name = this.handoffName.length > 0 ? this.handoffName : `${this.handoffUser}@${this.handoffHost}`;
    rec.host = this.handoffHost;
    const p = Number(this.handoffPort);
    rec.port = Number.isFinite(p) && p > 0 && p < 65536 ? p : 22;
    rec.user = this.handoffUser.length > 0 ? this.handoffUser : 'root';
    rec.note = this.handoffFp.length > 0 ? `扫码接力 · ${this.handoffFp}` : '扫码接力';
    rec.updatedAt = Date.now();
    saveHost(getContext(this) as common.UIAbilityContext, rec);
    this.hosts = listHosts(getContext(this) as common.UIAbilityContext);
    AppStorage.setOrCreate<number>(HOSTS_REV_KEY, Date.now());
    this.handoffOpen = false;
    this.handoffMsg = '';
    this.handoffText = '';
    this.onEdit(rec);
  }
"""
if anchor_m in src and "applyHandoff" not in src:
    src = src.replace(anchor_m, anchor_m + methods, 1)

# 4) 顶栏入口：在 ＋ 之前插入「⛶」
old_plus = """          Text('＋')
            .fontSize(22)"""
new_plus = """          Text('⛶')
            .fontSize(17)
            .width(34)
            .height(36)
            .textAlign(TextAlign.Center)
            .fontColor(AppTheme.c('text-secondary'))
            .onClick(() => {
              this.handoffOpen = true;
              this.handoffMsg = '';
            })
          Text('＋')
            .fontSize(22)"""
if old_plus in src:
    src = src.replace(old_plus, new_plus, 1)

io.open(p, "w", encoding="utf-8", newline="").write(src)
print("changed:", src != orig)
