# -*- coding: utf-8 -*-
"""鸿蒙 E5/6.4.5：把 TransferHub 的进度/终态接到 xfer-notify 通知。"""
import io, os

p = os.path.join(r"B:\Users\ZhenAn\Documents\deepseek-harness\default-workspace\EasySSH",
                 r"harmony\entry\src\main\ets\pages\TransferQueue.ets")
src = io.open(p, encoding="utf-8").read()
orig = src

# 1) import
if "xfer-notify" not in src:
    anchor = "import { fileIo } from '@kit.CoreFileKit';"
    if anchor in src:
        src = src.replace(anchor, anchor + "\nimport { notifyXfer, cancelXferNotify } from '../common/xfer-notify';", 1)
    else:
        # 退化：加在第一个 import 后
        i = src.find("\nimport ")
        src = src[:i] + "\nimport { notifyXfer, cancelXferNotify } from '../common/xfer-notify';" + src[i:]

# 2) 进度回调里刷通知
old_prog = """          const elapsed = Math.max(1, Date.now() - task.startedAt);
          task.speedBps = Math.round(got * 1000 / elapsed);
          TransferHub.notify();"""
new_prog = """          const elapsed = Math.max(1, Date.now() - task.startedAt);
          task.speedBps = Math.round(got * 1000 / elapsed);
          TransferHub.notify();
          // E5/6.4.5：进度通知（与安卓 NotifyCenter 对齐）
          notifyXfer({
            name: task.name, bytes: task.transferred, total: task.total,
            state: 'running', running: TransferHub.countRunning(),
          });"""
if old_prog in src:
    src = src.replace(old_prog, new_prog, 1)

# 3) 成功后按状态刷通知 + 全部结束时撤销
old_done = """          task.finishedAt = Date.now();
        } catch (e) {
          const emsg = (e as Error).message;"""
new_done = """          task.finishedAt = Date.now();
          // E5/6.4.5：终态通知
          const st: string = task.state === XferState.Done ? 'done'
            : (task.state === XferState.Paused ? 'paused' : 'error');
          notifyXfer({
            name: task.name, bytes: task.transferred, total: task.total,
            state: st, running: TransferHub.countRunning(),
          });
          if (TransferHub.countRunning() === 0) {
            setTimeout(() => {
              if (TransferHub.countRunning() === 0) {
                cancelXferNotify();  // 完成态给 3 秒可见窗口后撤销
              }
            }, 3000);
          }
        } catch (e) {
          const emsg = (e as Error).message;"""
if old_done in src:
    src = src.replace(old_done, new_done, 1)
    print("done-hook ok")

# 4) 异常分支结束时也刷通知
old_err = """          task.finishedAt = Date.now();
          TransferHub.notify();"""
new_err = """          task.finishedAt = Date.now();
          TransferHub.notify();
          notifyXfer({
            name: task.name, bytes: task.transferred, total: task.total,
            state: task.state === XferState.Paused ? 'paused' : 'error',
            running: TransferHub.countRunning(),
          });
          if (TransferHub.countRunning() === 0) {
            setTimeout(() => {
              if (TransferHub.countRunning() === 0) {
                cancelXferNotify();
              }
            }, 3000);
          }"""
if old_err in src:
    src = src.replace(old_err, new_err, 1)
    print("error-hook ok")

io.open(p, "w", encoding="utf-8", newline="").write(src)
print("changed:", src != orig)
