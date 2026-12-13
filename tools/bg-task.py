# -*- coding: utf-8 -*-
"""鸿蒙 6.4.6：后台长时任务（DATA_TRANSFER）。
- xfer-notify.ets 增加 bindCtx/startBg/stopBg
- TerminalPage 在入队前 bindCtx + startBg
- TransferQueue 在无运行任务时 stopBg
"""
import io, os

base = r"B:\Users\ZhenAn\Documents\deepseek-harness\default-workspace\EasySSH\harmony\entry\src\main\ets"
p_notify = os.path.join(base, r"common\xfer-notify.ets")
p_term = os.path.join(base, r"pages\TerminalPage.ets")
p_queue = os.path.join(base, r"pages\TransferQueue.ets")

# ---------- 1) xfer-notify：后台长任务 ----------
src = io.open(p_notify, encoding="utf-8").read()
if "startBackgroundRunning" not in src:
    src = src.replace(
        "import { hilog } from '@kit.PerformanceAnalysisKit';",
        "import { hilog } from '@kit.PerformanceAnalysisKit';\n"
        "import { common } from '@kit.AbilityKit';\n"
        "import { wantAgent } from '@kit.AbilityKit';\n"
        "import { backgroundTaskManager } from '@kit.BackgroundTasksKit';",
        1,
    )
    src += """

/* ================= 6.4.6 后台长时任务（DATA_TRANSFER） ================= */

let abilityCtx: common.UIAbilityContext | null = null;
let bgRunning: boolean = false;

/** 由页面在入队前绑定 UIAbilityContext（后台任务必须携带） */
export function bindXferContext(c: common.UIAbilityContext): void {
  abilityCtx = c;
}

/** 传输开始：申请后台长时任务，切后台/锁屏不被系统回收 */
export async function startXferBackground(): Promise<void> {
  const ctx = abilityCtx;
  if (ctx === null || bgRunning) {
    return;
  }
  try {
    const info: wantAgent.WantAgentInfo = {
      wants: [{
        bundleName: 'cn.easyssh.app',
        abilityName: 'EntryAbility',
      }],
      actionType: wantAgent.OperationType.START_ABILITY,
      requestCode: 0,
      actionFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG],
    };
    const agent: wantAgent.WantAgent = await wantAgent.getWantAgent(info);
    await backgroundTaskManager.startBackgroundRunning(
      ctx, backgroundTaskManager.BackgroundMode.DATA_TRANSFER, agent);
    bgRunning = true;
    hilog.info(0, TAG, 'bg task started (DATA_TRANSFER)');
  } catch (e) {
    hilog.warn(0, TAG, 'bg start fail: %{public}s', (e as Error).message);
  }
}

/** 全部任务结束：释放后台长时任务 */
export async function stopXferBackground(): Promise<void> {
  const ctx = abilityCtx;
  if (ctx === null || !bgRunning) {
    return;
  }
  try {
    await backgroundTaskManager.stopBackgroundRunning(ctx);
    hilog.info(0, TAG, 'bg task stopped');
  } catch (e) {
    hilog.warn(0, TAG, 'bg stop fail: %{public}s', (e as Error).message);
  }
  bgRunning = false;
}
"""
    io.open(p_notify, "w", encoding="utf-8", newline="").write(src)
    print("xfer-notify: bg task added")

# ---------- 2) TerminalPage：入队前 bind + start ----------
t = io.open(p_term, encoding="utf-8").read()
old_imp = "import { TransferHub } from './TransferQueue';"
new_imp = ("import { TransferHub } from './TransferQueue';\n"
           "import { bindXferContext, startXferBackground } from '../common/xfer-notify';")
if old_imp in t and "bindXferContext" not in t:
    t = t.replace(old_imp, new_imp, 1)

old_dl = """      const id: number = TransferHub.enqueue('down', name, remote.trim(), local, 0, s);"""
new_dl = """      // 6.4.6：先绑 UIAbilityContext 再入队，随后申请后台长时任务
      bindXferContext(ctx);
      startXferBackground();
      const id: number = TransferHub.enqueue('down', name, remote.trim(), local, 0, s);"""
if old_dl in t:
    t = t.replace(old_dl, new_dl, 1)

old_ul = """      const id: number = TransferHub.enqueue('up', nm, remoteFullPath.trim(), local, 0, s);"""
new_ul = """      bindXferContext(ctx);
      startXferBackground();
      const id: number = TransferHub.enqueue('up', nm, remoteFullPath.trim(), local, 0, s);"""
if old_ul in t:
    t = t.replace(old_ul, new_ul, 1)

io.open(p_term, "w", encoding="utf-8", newline="").write(t)
print("TerminalPage: bind+start wired")

# ---------- 3) TransferQueue：空闲时释放 ----------
q = io.open(p_queue, encoding="utf-8").read()
if "stopXferBackground" not in q:
    q = q.replace("import { notifyXfer, cancelXferNotify } from '../common/xfer-notify';",
                  "import { notifyXfer, cancelXferNotify, stopXferBackground } from '../common/xfer-notify';", 1)
    # 两处 countRunning()==0 的 setTimeout 里补 stopXferBackground
    q = q.replace("""              if (TransferHub.countRunning() === 0) {
                cancelXferNotify();  // 完成态给 3 秒可见窗口后撤销
              }""",
                  """              if (TransferHub.countRunning() === 0) {
                cancelXferNotify();  // 完成态给 3 秒可见窗口后撤销
                stopXferBackground();
              }""")
    q = q.replace("""              if (TransferHub.countRunning() === 0) {
                cancelXferNotify();
              }""",
                  """              if (TransferHub.countRunning() === 0) {
                cancelXferNotify();
                stopXferBackground();
              }""")
    io.open(p_queue, "w", encoding="utf-8", newline="").write(q)
    print("TransferQueue: stop wired")
