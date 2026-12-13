# EasySSH 手机版第 2 棒回归清单（CH-A + CH-B，≤2h）

> 生效条件（批复原文）：自第 1 棒（EasyRDP-mobile）在申请区追加释放行、且占用表显示两通道已释放之时起算。
> 执行时先把本文件当 checklist 逐项勾选；截图全部归档 docs/it-r*.jpeg/png。

## 0. 装机（双端）
- [ ] CH-B：hdc install -r harmony/entry/build/default/outputs/default/entry-default-signed.hap（最新：快捷指令种子 + reviewer 修复 + 品牌图标）
- [ ] CH-A：adb install -r android/app/build/outputs/apk/debug/app-debug.apk（最新：ad-int 修复版，含品牌图标 mipmap）

## 1. 品牌一致性
- [ ] 双端桌面图标 = 蓝色闪电 Windows 品牌图标（截图）
- [ ] 双端应用名 EasySSH；顶栏/关于页标识与 Windows 一致

## 2. 终端真连接链路（ad-int blocker 修复验证）
- [ ] CH-A：新建主机 192.168.200.25:2222（test/test123）→ 点卡片连接 → 终端出现 "EasySSH test server connected." + prompt
- [ ] 输入 whoami 有回显；辅助键条 Ctrl+C 等注入生效
- [ ] 快捷命令 chips：默认 11 条种子横滚显示；点击注入执行；长按/▸ 管理面板增删改排序保存；用户清空后尊重（清空→重进不复活）
- [ ] 断线重连 H3：杀 dev server → ◐黄条倒计时 n/5 → 重启 server → 重连成功绿字
- [ ] CH-B：同上（term 快速链路 + chips 11 条种子/旧种子自动迁移）
- [ ] 双端 SFTP：连 dev server 后传输 Tab 列出 welcome.txt/big.bin；上传/下载/新建目录/重命名/删除各一轮
- [ ] 重复主机去重（保存同 name+host+port+user 不产生第二条）

## 3. 启动锁全链路（reviewer B2/B3 验证）
- [ ] CH-A（安卓）：我的→启动锁开启 → 无 PIN 先弹 6 位两遍设置 → 锁定 → 冷启锁屏 → 生物识别/PIN 解锁成功
- [ ] CH-B（鸿蒙）：开关写 gateway_cfg/lock.enabled 生效；PIN 设置对话框 → Lock 页解锁
- [ ] 关闭锁后回原状态

## 4. WebDAV 三端互通（reviewer B1 验证）
- [ ] 服务器：PC wsgidav http://192.168.200.25:8899/（匿名，tools/davroot）
- [ ] CH-A：配置 URL+备份口令 → 推送 → curl PROPFIND 见 .esshbak
- [ ] CH-B：拉取同一 URL → 会话/known_hosts/快捷命令落地
- [ ] CH-B 推 → CH-A 拉 → 往返一致；桌面端键格式兼容（host:port 无前缀）
- [ ] 敏感字段（口令/私钥/token）不出现在 davroot 落盘文件明文中（grep 验证）

## 5. 主题与四语
- [ ] 双端浅色主题四页走查（accent=#059669 深档，无错档绿）
- [ ] 双端深色主题 accent=#10B981（回归基线）
- [ ] 四语切换各一轮（zh-CN/zh-TW/en/ko）：zh-TW 真繁体（儲存/連線/網路），en/ko 布局无溢出（重点：底部 Tab、按钮组、设置行）
- [ ] 切换即时生效不重启

## 6. 扫码接力（Windows 端验证，零真机）
- [ ] Windows 端 cargo check 已过；桌面会话右键"扫码到手机"模态出码 + 120s 倒计时 + 配对码 8 组
- [ ] 手机端导入 UI 缺口（M4，reviewer M4 已报告）——记录不阻塞发布，注明"手机扫码导入为下一版本能力"

## 7. 收尾（v3 第五节：单通道先完成先释放）
- [ ] **CH-A 与 CH-B 哪端先跑完，立即单独追加释放行（[EasySSH主线+HH:mm] 释放 CH-x），不整单拖**；长于 30 分钟的阶段滚动释放
- [ ] 双端设备恢复原状（卸载测试包或保留按 YG 习惯——默认保留）
- [ ] 回归结果汇总 + 截图清单 → docs/
- [ ] 双通道全部释放后，第 3 棒 XDownload 起算
- [ ] 通过后进入发布流程（prepare-release/smoke-gate/push-release）
