# 移动端 i18n 长度风险清单（§5.5 构建期长度审计）

> 生成口径：`scripts/_len-audit.mjs`，数据源 harmony `common/i18n.ets` 四段运行时词典（ZH=TW=EN=KO=458 key）。
> 占位符 `{0}..{n}` 折算 1 字符；zh-TW 与 zh 长度近似（±3% 抽检），不参与比值审计。
> 高风险判定：**en 或 ko 字符长度 > zh × 1.8**（docs/mobile-ui-design.md §5.5 工程验收 1）。

- 词条总数：458（mobile.* 327 + 桌面遗留/壳层 131）
- 超阈值（en/ko > zh×1.8）：378 个，其中**真截断风险（zh≥5）174 个**、短基线比值虚高（zh≤4）204 个

## 高风险清单 A：真截断风险（zh ≥5 字符且超阈值，按比值降序）

| key | zh | en | ko | en/zh | ko/zh | 使用页面 | 组件规则（§5.5） |
|---|---|---|---|---|---|---|---|
| `mobile.sftp.toastLsFail` | 5 | 24 | 10 | 4.80 | 2.00 | SftpBrowse | 见 §5.5 表 |
| `mobile.me.langSub` | 8 | 37 | 12 | 4.63 | 1.50 | Me | 见 §5.5 表 |
| `mobile.hostEdit.fpFirst` | 21 | 91 | 35 | 4.33 | 1.67 | HostEdit | 见 §5.5 表 |
| `common.manualClosed` | 5 | 21 | 10 | 4.20 | 2.00 | 跨页公共 | 见 §5.5 表 |
| `cfg.loginFetch` | 10 | 42 | 20 | 4.20 | 2.00 | ConfigPage/Index | 见 §5.5 表 |
| `mobile.tools.toastInvalid` | 5 | 21 | 8 | 4.20 | 1.60 | Tools | 见 §5.5 表 |
| `mobile.me.appGroup` | 5 | 21 | 7 | 4.20 | 1.40 | Me | 见 §5.5 表 |
| `mobile.me.invalid` | 5 | 21 | 8 | 4.20 | 1.60 | Me | 见 §5.5 表 |
| `mobile.sftp.emptyRemote` | 6 | 25 | 14 | 4.17 | 2.33 | SftpBrowse | 见 §5.5 表 |
| `mobile.sftp.emptyLocal` | 6 | 24 | 14 | 4.00 | 2.33 | SftpBrowse | 见 §5.5 表 |
| `mobile.sftp.toastNeedSession` | 13 | 52 | 28 | 4.00 | 2.15 | SftpBrowse | 见 §5.5 表 |
| `mobile.tools.macroTodo` | 15 | 59 | 23 | 3.93 | 1.53 | Tools | 见 §5.5 表 |
| `gw.cfgMissingSave` | 17 | 66 | 36 | 3.88 | 2.12 | ConfigPage/Index | 见 §5.5 表 |
| `gw.invalidAddr` | 6 | 23 | 15 | 3.83 | 2.50 | ConfigPage/Index | 见 §5.5 表 |
| `kh.empty` | 20 | 76 | 31 | 3.80 | 1.55 | ConfigPage | 见 §5.5 表 |
| `gw.reasonUnreachable` | 5 | 19 | 11 | 3.80 | 2.20 | ConfigPage/Index | 见 §5.5 表 |
| `mobile.hostEdit.fpAccept` | 5 | 19 | 7 | 3.80 | 1.40 | HostEdit | 见 §5.5 表 |
| `mobile.me.khEmpty` | 15 | 57 | 21 | 3.80 | 1.40 | Me | 见 §5.5 表 |
| `mobile.hostEdit.knockNote` | 22 | 83 | 38 | 3.77 | 1.73 | HostEdit | 见 §5.5 表 |
| `cfg.loggingIn` | 7 | 26 | 12 | 3.71 | 1.71 | ConfigPage/Index | 见 §5.5 表 |
| `mobile.common.comingSoon` | 13 | 47 | 19 | 3.62 | 1.46 | — | 见 §5.5 表 |
| `mobile.tools.gridForwardSub` | 7 | 25 | 10 | 3.57 | 1.43 | Tools | 见 §5.5 表 |
| `term.reconnectManualHint` | 13 | 46 | 23 | 3.54 | 1.77 | TerminalPage | 见 §5.5 表 |
| `sftp.empty` | 10 | 35 | 22 | 3.50 | 2.20 | TerminalPage(SFTP) | 见 §5.5 表 |
| `mobile.tools.bcCandidates` | 12 | 42 | 16 | 3.50 | 1.33 | Tools | 见 §5.5 表 |
| `mobile.hostList.emptyHint` | 13 | 45 | 26 | 3.46 | 2.00 | HostList | 见 §5.5 表 |
| `mobile.tools.bcEmpty` | 31 | 107 | 50 | 3.45 | 1.61 | Tools | 见 §5.5 表 |
| `kh.cleared` | 7 | 24 | 9 | 3.43 | 1.29 | ConfigPage | 见 §5.5 表 |
| `mobile.tools.gridPingSub` | 7 | 24 | 9 | 3.43 | 1.29 | Tools | 见 §5.5 表 |
| `mobile.me.note` | 25 | 85 | 48 | 3.40 | 1.92 | Me | 见 §5.5 表 |
| `mobile.tools.knockBindHint` | 25 | 85 | 37 | 3.40 | 1.48 | Tools | 见 §5.5 表 |
| `mobile.me.upGroup` | 5 | 17 | 10 | 3.40 | 2.00 | Me | 见 §5.5 表 |
| `mobile.me.fbTodo` | 18 | 61 | 29 | 3.39 | 1.61 | Me | 见 §5.5 表 |
| `cfg.tlsNote` | 54 | 182 | 97 | 3.37 | 1.80 | ConfigPage/Index | 见 §5.5 表 |
| `cfg.loginNoResources` | 17 | 57 | 31 | 3.35 | 1.82 | ConfigPage/Index | 见 §5.5 表 |
| `cfg.pickedResource` | 6 | 20 | 10 | 3.33 | 1.67 | ConfigPage/Index | 见 §5.5 表 |
| `mobile.hostEdit.fpSaved` | 6 | 20 | 9 | 3.33 | 1.50 | HostEdit | 见 §5.5 表 |
| `mobile.me.spaHost` | 6 | 20 | 8 | 3.33 | 1.33 | Me | 见 §5.5 表 |
| `mobile.me.passphraseBad` | 12 | 40 | 22 | 3.33 | 1.83 | Me | 见 §5.5 表 |
| `mobile.sftp.notConnected` | 16 | 53 | 29 | 3.31 | 1.81 | SftpBrowse | 见 §5.5 表 |
| `mobile.hostEdit.gwResPh` | 10 | 33 | 18 | 3.30 | 1.80 | HostEdit | 见 §5.5 表 |
| `mobile.hostEdit.testLocal` | 20 | 66 | 32 | 3.30 | 1.60 | HostEdit | 见 §5.5 表 |
| `mobile.sftp.toastEnqueuedDown` | 7 | 23 | 13 | 3.29 | 1.86 | SftpBrowse | 见 §5.5 表 |
| `mobile.tools.gridKnockSub` | 7 | 23 | 11 | 3.29 | 1.57 | Tools | 见 §5.5 表 |
| `gw.resListFail` | 11 | 36 | 17 | 3.27 | 1.55 | ConfigPage/Index | 见 §5.5 表 |
| `gw.hintUnreachable` | 20 | 65 | 36 | 3.25 | 1.80 | ConfigPage/Index | 见 §5.5 表 |
| `mobile.me.spaPorts` | 12 | 39 | 17 | 3.25 | 1.42 | Me | 见 §5.5 表 |
| `mobile.hostList.locateLater` | 13 | 42 | 20 | 3.23 | 1.54 | HostList | 见 §5.5 表 |
| `gw.otpRequiredShort` | 19 | 61 | 34 | 3.21 | 1.79 | ConfigPage/Index | 见 §5.5 表 |
| `mobile.sftp.actUpload` | 5 | 16 | 8 | 3.20 | 1.60 | SftpBrowse | 见 §5.5 表 |
| `mobile.hostEdit.gwNeedCfg` | 27 | 86 | 56 | 3.19 | 2.07 | HostEdit | 见 §5.5 表 |
| `mobile.tools.knockBind` | 6 | 19 | 9 | 3.17 | 1.50 | Tools | 见 §5.5 表 |
| `mobile.tools.bcTodo` | 19 | 60 | 32 | 3.16 | 1.68 | Tools | 见 §5.5 表 |
| `term.pasteClipKey` | 7 | 22 | 13 | 3.14 | 1.86 | TerminalPage | 见 §5.5 表 |
| `cfg.saveBtn` | 7 | 22 | 11 | 3.14 | 1.57 | ConfigPage/Index | 见 §5.5 表 |
| `sftp.noLocal` | 10 | 31 | 21 | 3.10 | 2.10 | TerminalPage(SFTP) | 见 §5.5 表 |
| `mobile.hostEdit.testGwOk` | 10 | 31 | 19 | 3.10 | 1.90 | HostEdit | 见 §5.5 表 |
| `mobile.tools.knockPorts` | 12 | 37 | 17 | 3.08 | 1.42 | Tools | 见 §5.5 表 |
| `kh.noneFirst` | 26 | 80 | 40 | 3.08 | 1.54 | ConfigPage | 见 §5.5 表 |
| `gw.hintUnknown` | 17 | 52 | 35 | 3.06 | 2.06 | ConfigPage/Index | 见 §5.5 表 |
| `mobile.hostEdit.bootPh` | 17 | 52 | 28 | 3.06 | 1.65 | HostEdit | 见 §5.5 表 |
| `term.disconnectedWhy` | 5 | 15 | 8 | 3.00 | 1.60 | TerminalPage | 见 §5.5 表 |
| `gw.invalidAddrSuffix` | 6 | 18 | 8 | 3.00 | 1.33 | ConfigPage/Index | 见 §5.5 表 |
| `mobile.sftp.actDirDownload` | 5 | 15 | 7 | 3.00 | 1.40 | SftpBrowse | 见 §5.5 表 |
| `mobile.sftp.toastEnqueuedUp` | 7 | 21 | 12 | 3.00 | 1.71 | SftpBrowse | 见 §5.5 表 |
| `mobile.tools.gridBroadcastSub` | 7 | 21 | 11 | 3.00 | 1.57 | Tools | 见 §5.5 表 |
| `mobile.tools.fwdScope` | 12 | 36 | 17 | 3.00 | 1.42 | Tools | 见 §5.5 表 |
| `mobile.tools.quickScope` | 12 | 36 | 17 | 3.00 | 1.42 | Tools | 见 §5.5 表 |
| `mobile.me.gwTestOk` | 6 | 18 | 8 | 3.00 | 1.33 | Me | 见 §5.5 表 |
| `mobile.me.syncSaved` | 11 | 33 | 17 | 3.00 | 1.55 | Me | 见 §5.5 表 |
| `mobile.me.keySaved` | 9 | 27 | 12 | 3.00 | 1.33 | Me | 见 §5.5 表 |
| `mobile.me.passphrase` | 16 | 47 | 22 | 2.94 | 1.38 | Me | 见 §5.5 表 |
| `index.otpBanner` | 29 | 85 | 43 | 2.93 | 1.48 | ConfigPage/Index | 见 §5.5 表 |
| `term.reconnectAttemptFail` | 14 | 41 | 21 | 2.93 | 1.50 | TerminalPage | 见 §5.5 表 |
| `mobile.me.appLockSub` | 13 | 38 | 27 | 2.92 | 2.08 | Me | 见 §5.5 表 |
| `gw.resourceMissing` | 9 | 26 | 10 | 2.89 | 1.11 | ConfigPage/Index | 见 §5.5 表 |
| `cfg.otpLabel` | 27 | 77 | 40 | 2.85 | 1.48 | ConfigPage/Index | 见 §5.5 表 |
| `mobile.me.appearanceSub` | 13 | 37 | 17 | 2.85 | 1.31 | Me | 见 §5.5 表 |
| `mobile.sftp.toastLocalMkdir` | 5 | 14 | 6 | 2.80 | 1.20 | SftpBrowse | 见 §5.5 表 |
| `mobile.transfer.clearDone` | 5 | 14 | 9 | 2.80 | 1.80 | TransferQueue | 见 §5.5 表 |
| `mobile.me.khSub` | 18 | 50 | 27 | 2.78 | 1.50 | Me | 见 §5.5 表 |
| `gw.otpRequiredCfg` | 28 | 77 | 42 | 2.75 | 1.50 | ConfigPage/Index | 见 §5.5 表 |
| `mobile.hostEdit.testFail` | 8 | 22 | 10 | 2.75 | 1.25 | HostEdit | 见 §5.5 表 |
| `mobile.lock.bioUse` | 8 | 22 | 10 | 2.75 | 1.25 | Lock | 见 §5.5 表 |
| `mobile.me.spa` | 8 | 22 | 11 | 2.75 | 1.38 | Me | 见 §5.5 表 |
| `mobile.me.lockEnable` | 15 | 41 | 24 | 2.73 | 1.60 | Me | 见 §5.5 表 |
| `gw.hintResourceNotFound` | 33 | 90 | 51 | 2.73 | 1.55 | ConfigPage/Index | 见 §5.5 表 |
| `mobile.me.skinTodo` | 27 | 73 | 39 | 2.70 | 1.44 | Me | 见 §5.5 表 |
| `mobile.me.syncPullOk` | 28 | 75 | 41 | 2.68 | 1.46 | Me | 见 §5.5 表 |
| `gw.tunnelConnecting` | 6 | 16 | 10 | 2.67 | 1.67 | ConfigPage/Index | 见 §5.5 表 |
| `mobile.lock.bioRetry` | 6 | 16 | 9 | 2.67 | 1.50 | Lock | 见 §5.5 表 |
| `cfg.tokenTtlNote` | 85 | 226 | 100 | 2.66 | 1.18 | ConfigPage/Index | 见 §5.5 表 |
| `term.fpPlaceholder` | 20 | 53 | 31 | 2.65 | 1.55 | TerminalPage | 见 §5.5 表 |
| `gw.loginOkTtl` | 17 | 45 | 20 | 2.65 | 1.18 | ConfigPage/Index | 见 §5.5 表 |
| `mobile.transfer.notifyTodo` | 25 | 66 | 37 | 2.64 | 1.48 | TransferQueue | 见 §5.5 表 |
| `common.clipEmpty` | 11 | 29 | 22 | 2.64 | 2.00 | 跨页公共 | 见 §5.5 表 |
| `common.clipReadFail` | 11 | 29 | 15 | 2.64 | 1.36 | 跨页公共 | 见 §5.5 表 |
| `mobile.hostEdit.keyPass` | 8 | 21 | 10 | 2.63 | 1.25 | HostEdit | 见 §5.5 表 |
| `mobile.me.keyGenOk` | 10 | 26 | 11 | 2.60 | 1.10 | Me | 见 §5.5 表 |
| `cfg.openBrowserFail` | 17 | 44 | 27 | 2.59 | 1.59 | ConfigPage/Index | 见 §5.5 表 |
| `mobile.hostEdit.advKnock` | 12 | 31 | 16 | 2.58 | 1.33 | HostEdit | 见 §5.5 表 |
| `cfg.authUserpassBtn` | 14 | 36 | 22 | 2.57 | 1.57 | ConfigPage/Index | 见 §5.5 表 |
| `mobile.me.spaSub` | 13 | 33 | 17 | 2.54 | 1.31 | Me | 见 §5.5 表 |
| `gw.loginNoTokenField` | 15 | 38 | 19 | 2.53 | 1.27 | ConfigPage/Index | 见 §5.5 表 |
| `mobile.sftp.toastTodo` | 23 | 58 | 33 | 2.52 | 1.43 | SftpBrowse | 见 §5.5 表 |
| `gw.otpRequiredFull` | 27 | 68 | 38 | 2.52 | 1.41 | ConfigPage/Index | 见 §5.5 表 |
| `cfg.needUsername` | 8 | 20 | 13 | 2.50 | 1.63 | ConfigPage/Index | 见 §5.5 表 |
| `mobile.me.spaKey` | 18 | 45 | 22 | 2.50 | 1.22 | Me | 见 §5.5 表 |
| `mobile.me.upTodo` | 27 | 67 | 42 | 2.48 | 1.56 | Me | 见 §5.5 表 |
| `cfg.loginResources` | 19 | 47 | 25 | 2.47 | 1.32 | ConfigPage/Index | 见 §5.5 表 |
| `cfg.subtitle` | 58 | 142 | 87 | 2.45 | 1.50 | ConfigPage/Index | 见 §5.5 表 |
| `mobile.tools.knockDelay` | 9 | 22 | 10 | 2.44 | 1.11 | Tools | 见 §5.5 表 |
| `mobile.me.spaDelay` | 9 | 22 | 10 | 2.44 | 1.11 | Me | 见 §5.5 表 |
| `gw.connectFail` | 7 | 17 | 8 | 2.43 | 1.14 | ConfigPage/Index | 见 §5.5 表 |
| `mobile.hostList.connecting` | 7 | 17 | 10 | 2.43 | 1.43 | HostList | 见 §5.5 表 |
| `mobile.tools.fwdTodo` | 21 | 51 | 29 | 2.43 | 1.38 | Tools | 见 §5.5 表 |
| `gw.unreachableExhausted` | 20 | 48 | 27 | 2.40 | 1.35 | ConfigPage/Index | 见 §5.5 表 |
| `mobile.hostList.count` | 5 | 12 | 6 | 2.40 | 1.20 | HostList | 见 §5.5 表 |
| `mobile.me.keysSub` | 15 | 36 | 20 | 2.40 | 1.33 | Me | 见 §5.5 表 |
| `cfg.authTokenBtn` | 17 | 40 | 22 | 2.35 | 1.29 | ConfigPage/Index | 见 §5.5 表 |
| `cfg.reissueBody` | 68 | 159 | 84 | 2.34 | 1.24 | ConfigPage/Index | 见 §5.5 表 |
| `mobile.me.gwTestFail` | 6 | 14 | 8 | 2.33 | 1.33 | Me | 见 §5.5 表 |
| `mobile.me.pgAppearance` | 12 | 28 | 16 | 2.33 | 1.33 | Me | 见 §5.5 表 |
| `gw.cfgMissing` | 25 | 58 | 29 | 2.32 | 1.16 | ConfigPage/Index | 见 §5.5 表 |
| `term.reconnectFailed` | 16 | 37 | 20 | 2.31 | 1.25 | TerminalPage | 见 §5.5 表 |
| `gw.resListHttp` | 16 | 37 | 21 | 2.31 | 1.31 | ConfigPage/Index | 见 §5.5 表 |
| `mobile.lock.coolFail` | 13 | 30 | 18 | 2.31 | 1.38 | Lock | 见 §5.5 表 |
| `mobile.tools.gridMacroSub` | 10 | 23 | 11 | 2.30 | 1.10 | Tools | 见 §5.5 表 |
| `mobile.lock.unset` | 30 | 68 | 48 | 2.27 | 1.60 | Lock | 见 §5.5 表 |
| `gw.unreachableExhaustedWhy` | 23 | 52 | 31 | 2.26 | 1.35 | ConfigPage/Index | 见 §5.5 表 |
| `mobile.hostEdit.passPh` | 8 | 18 | 12 | 2.25 | 1.50 | HostEdit | 见 §5.5 表 |
| `mobile.me.keyImport` | 8 | 18 | 13 | 2.25 | 1.63 | Me | 见 §5.5 表 |
| `mobile.me.appLockTodo` | 29 | 65 | 38 | 2.24 | 1.31 | Me | 见 §5.5 表 |
| `mobile.tools.stepArgPh` | 21 | 47 | 24 | 2.24 | 1.14 | Tools | 见 §5.5 表 |
| `gw.hintAuthPlaceholderDenied` | 57 | 127 | 88 | 2.23 | 1.54 | ConfigPage/Index | 见 §5.5 表 |
| `gw.retryIn` | 19 | 42 | 28 | 2.21 | 1.47 | ConfigPage/Index | 见 §5.5 表 |
| `term.reconnectIn` | 25 | 55 | 29 | 2.20 | 1.16 | TerminalPage | 见 §5.5 表 |
| `cfg.usernamePh` | 15 | 33 | 18 | 2.20 | 1.20 | ConfigPage/Index | 见 §5.5 表 |
| `mobile.hostList.delBody` | 15 | 33 | 31 | 2.20 | 2.07 | HostList | 见 §5.5 表 |
| `mobile.hostEdit.gwRes` | 5 | 11 | 6 | 2.20 | 1.20 | HostEdit | 见 §5.5 表 |
| `mobile.me.gwResource` | 5 | 11 | 6 | 2.20 | 1.20 | Me | 见 §5.5 表 |
| `mobile.me.gwSaved` | 16 | 35 | 23 | 2.19 | 1.44 | Me | 见 §5.5 表 |
| `gw.hintAuthFailed` | 34 | 74 | 42 | 2.18 | 1.24 | ConfigPage/Index | 见 §5.5 表 |
| `cfg.pasteTokenBtn` | 12 | 26 | 14 | 2.17 | 1.17 | ConfigPage/Index | 见 §5.5 表 |
| `mobile.sftp.localPanel` | 6 | 13 | 8 | 2.17 | 1.33 | SftpBrowse | 见 §5.5 表 |
| `term.readyGateway` | 14 | 30 | 21 | 2.14 | 1.50 | TerminalPage | 见 §5.5 表 |
| `term.pastedKey` | 23 | 49 | 30 | 2.13 | 1.30 | TerminalPage | 见 §5.5 表 |
| `mobile.lock.pinUse` | 9 | 19 | 11 | 2.11 | 1.22 | Lock | 见 §5.5 表 |
| `mobile.transfer.empty` | 27 | 57 | 30 | 2.11 | 1.11 | TransferQueue | 见 §5.5 表 |
| `mobile.hostEdit.fpTitle` | 19 | 39 | 24 | 2.05 | 1.26 | HostEdit | 见 §5.5 表 |
| `mobile.me.syncNeedUrl` | 19 | 39 | 26 | 2.05 | 1.37 | Me | 见 §5.5 表 |
| `gw.tokenInvalidHint` | 35 | 71 | 40 | 2.03 | 1.14 | ConfigPage/Index | 见 §5.5 表 |
| `sftp.pathPlaceholder` | 11 | 22 | 14 | 2.00 | 1.27 | TerminalPage(SFTP) | 见 §5.5 表 |
| `term.sshPass` | 6 | 12 | 8 | 2.00 | 1.33 | TerminalPage | 见 §5.5 表 |
| `term.connecting` | 7 | 14 | 8 | 2.00 | 1.14 | TerminalPage | 见 §5.5 表 |
| `cfg.otpPlaceholder` | 6 | 12 | 6 | 2.00 | 1.00 | ConfigPage/Index | 见 §5.5 表 |
| `mobile.hostList.searchPh` | 14 | 28 | 16 | 2.00 | 1.14 | HostList | 见 §5.5 表 |
| `mobile.hostEdit.hostPh` | 6 | 12 | 9 | 2.00 | 1.50 | HostEdit | 见 §5.5 表 |
| `mobile.hostEdit.needName` | 7 | 14 | 11 | 2.00 | 1.57 | HostEdit | 见 §5.5 表 |
| `mobile.hostEdit.needHost` | 7 | 14 | 12 | 2.00 | 1.71 | HostEdit | 见 §5.5 表 |
| `mobile.me.lockOff` | 6 | 12 | 7 | 2.00 | 1.17 | Me | 见 §5.5 表 |
| `mobile.me.gatewaySub` | 22 | 44 | 22 | 2.00 | 1.00 | Me | 见 §5.5 表 |
| `mobile.me.syncTodo` | 44 | 88 | 52 | 2.00 | 1.18 | Me | 见 §5.5 表 |
| `term.pastePpkPh` | 28 | 55 | 38 | 1.96 | 1.36 | TerminalPage | 见 §5.5 表 |
| `mobile.me.themeTodo` | 42 | 81 | 51 | 1.93 | 1.21 | Me | 见 §5.5 表 |
| `mobile.me.appLock` | 13 | 25 | 16 | 1.92 | 1.23 | Me | 见 §5.5 表 |
| `mobile.lock.bioFail` | 20 | 38 | 25 | 1.90 | 1.25 | Lock | 见 §5.5 表 |
| `mobile.tools.knockHost` | 10 | 19 | 12 | 1.90 | 1.20 | Tools | 见 §5.5 表 |
| `term.reconnected` | 21 | 39 | 25 | 1.86 | 1.19 | TerminalPage | 见 §5.5 表 |
| `cfg.pastedToken` | 21 | 39 | 24 | 1.86 | 1.14 | ConfigPage/Index | 见 §5.5 表 |
| `cfg.reissueTitle` | 14 | 26 | 13 | 1.86 | 0.93 | ConfigPage/Index | 见 §5.5 表 |
| `term.readyDirect` | 12 | 22 | 18 | 1.83 | 1.50 | TerminalPage | 见 §5.5 表 |
| `gw.attempt` | 6 | 11 | 6 | 1.83 | 1.00 | ConfigPage/Index | 见 §5.5 表 |
| `term.connectedGw` | 23 | 42 | 30 | 1.83 | 1.30 | TerminalPage | 见 §5.5 表 |

## 高风险清单 B：短基线比值虚高（zh ≤4 字符，超阈值但低截断风险）

zh 简体信息密度最高（一词 2 字符），`保存/取消/主机/工具` 类短词在 en/ko 下比值天然超 1.8。
§5.5 已按「最长语言能放下」设计（按钮弹性宽 + 单行 ellipsis、Tab 固定 10sp），此类词不构成布局风险；保留记录供四语截图走查比对。

| key | zh | en | ko | en/zh | ko/zh | 使用页面 |
|---|---|---|---|---|---|---|
| `term.privateKey` | 2 | 11 | 4 | 5.50 | 2.00 | TerminalPage |
| `term.fingerprint` | 2 | 11 | 2 | 5.50 | 1.00 | TerminalPage |
| `mobile.hostEdit.authKey` | 2 | 11 | 4 | 5.50 | 2.00 | HostEdit |
| `mobile.sftp.propsPerm` | 2 | 11 | 2 | 5.50 | 1.00 | SftpBrowse |
| `common.disconnect` | 2 | 10 | 5 | 5.00 | 2.50 | 跨页公共 |
| `mobile.hostList.actLocation` | 3 | 15 | 5 | 5.00 | 1.67 | HostList |
| `mobile.me.appearance` | 2 | 10 | 2 | 5.00 | 1.00 | Me |
| `mobile.sftp.actProps` | 2 | 10 | 2 | 5.00 | 1.00 | SftpBrowse |
| `mobile.sftp.propsTitle` | 2 | 10 | 2 | 5.00 | 1.00 | SftpBrowse |
| `mobile.tools.gridMacro` | 3 | 15 | 7 | 5.00 | 2.33 | Tools |
| `mobile.tools.bcAll` | 2 | 10 | 5 | 5.00 | 2.50 | Tools |
| `mobile.me.connGroup` | 2 | 10 | 2 | 5.00 | 1.00 | Me |
| `mobile.me.skinPure` | 2 | 10 | 2 | 5.00 | 1.00 | Me |
| `mobile.hostList.stFpWarn` | 4 | 19 | 5 | 4.75 | 1.25 | HostList |
| `common.reconnect` | 2 | 9 | 3 | 4.50 | 1.50 | 跨页公共 |
| `mobile.tools.pingOk` | 2 | 9 | 5 | 4.50 | 2.50 | Tools |
| `mobile.me.fontSize` | 2 | 9 | 5 | 4.50 | 2.50 | Me |
| `sftp.notOpen` | 3 | 13 | 7 | 4.33 | 2.33 | TerminalPage(SFTP) |
| `mobile.me.gwAuthUserpass` | 4 | 17 | 7 | 4.25 | 1.75 | Me |
| `sftp.download` | 2 | 8 | 4 | 4.00 | 2.00 | TerminalPage(SFTP) |
| `common.optional` | 2 | 8 | 2 | 4.00 | 1.00 | 跨页公共 |
| `term.password` | 2 | 8 | 4 | 4.00 | 2.00 | TerminalPage |
| `term.passLabel` | 2 | 8 | 4 | 4.00 | 2.00 | TerminalPage |
| `term.disconnected` | 3 | 12 | 5 | 4.00 | 1.67 | TerminalPage |
| `gw.loginOk` | 4 | 16 | 6 | 4.00 | 1.50 | ConfigPage/Index |
| `cfg.passwordLabel` | 2 | 8 | 4 | 4.00 | 2.00 | ConfigPage/Index |
| `mobile.tab.transfer` | 2 | 8 | 2 | 4.00 | 1.00 | Index(TabNav) |
| `mobile.hostList.stReconn` | 3 | 12 | 5 | 4.00 | 1.67 | HostList |
| `mobile.hostEdit.grpAdv` | 2 | 8 | 2 | 4.00 | 1.00 | HostEdit |
| `mobile.hostEdit.notePh` | 2 | 8 | 2 | 4.00 | 1.00 | HostEdit |
| `mobile.hostEdit.authPass` | 2 | 8 | 4 | 4.00 | 2.00 | HostEdit |
| `mobile.hostEdit.fEncoding` | 2 | 8 | 3 | 4.00 | 1.50 | HostEdit |
| `mobile.me.security` | 2 | 8 | 2 | 4.00 | 1.00 | Me |
| `mobile.sftp.actDownload` | 2 | 8 | 4 | 4.00 | 2.00 | SftpBrowse |
| `mobile.sftp.toastOpFail` | 4 | 16 | 5 | 4.00 | 1.25 | SftpBrowse |
| `mobile.transfer.stateRunning` | 3 | 12 | 4 | 4.00 | 1.33 | TransferQueue |
| `mobile.tools.bcSelected` | 2 | 8 | 3 | 4.00 | 1.50 | Tools |
| `mobile.me.secGroup` | 2 | 8 | 2 | 4.00 | 1.00 | Me |
| `mobile.me.gwPass` | 2 | 8 | 4 | 4.00 | 2.00 | Me |
| `mobile.me.syncPass` | 2 | 8 | 4 | 4.00 | 2.00 | Me |
| `mobile.me.lang` | 2 | 8 | 2 | 4.00 | 1.00 | Me |
| `mobile.me.feedback` | 2 | 8 | 3 | 4.00 | 1.50 | Me |
| `gw.baseLabel` | 4 | 15 | 8 | 3.75 | 2.00 | ConfigPage/Index |
| `cfg.testConnBtn` | 4 | 15 | 6 | 3.75 | 1.50 | ConfigPage/Index |
| `mobile.hostList.empty` | 4 | 15 | 5 | 3.75 | 1.25 | HostList |
| `mobile.hostEdit.editTitle` | 4 | 15 | 5 | 3.75 | 1.25 | HostEdit |
| `mobile.hostEdit.btnTest` | 4 | 15 | 6 | 3.75 | 1.50 | HostEdit |
| `mobile.tools.gridForward` | 4 | 15 | 6 | 3.75 | 1.50 | Tools |
| `mobile.tools.gridBroadcast` | 4 | 15 | 9 | 3.75 | 2.25 | Tools |
| `mobile.tools.gridPing` | 4 | 15 | 6 | 3.75 | 1.50 | Tools |
| `mobile.me.gwBase` | 4 | 15 | 8 | 3.75 | 2.00 | Me |
| `mobile.me.gwTest` | 4 | 15 | 6 | 3.75 | 1.50 | Me |
| `mobile.me.spaEncrypt` | 4 | 15 | 6 | 3.75 | 1.50 | Me |
| `mobile.hostEdit.gwVia` | 3 | 11 | 8 | 3.67 | 2.67 | HostEdit |
| `mobile.tools.pingFail` | 3 | 11 | 5 | 3.67 | 1.67 | Tools |
| `common.connect` | 2 | 7 | 2 | 3.50 | 1.00 | 跨页公共 |
| `term.gatewayTunnel` | 4 | 14 | 8 | 3.50 | 2.00 | TerminalPage |
| `mobile.hostList.stOffline` | 2 | 7 | 4 | 3.50 | 2.00 | HostList |
| `mobile.hostList.actConnect` | 2 | 7 | 2 | 3.50 | 1.00 | HostList |
| `mobile.hostList.delTitle` | 4 | 14 | 5 | 3.50 | 1.25 | HostList |
| `mobile.hostEdit.newTitle` | 4 | 14 | 4 | 3.50 | 1.00 | HostEdit |
| `mobile.hostEdit.grpGw` | 2 | 7 | 5 | 3.50 | 2.50 | HostEdit |
| `mobile.sftp.refresh` | 2 | 7 | 5 | 3.50 | 2.50 | SftpBrowse |
| `mobile.sftp.confirmDelete` | 4 | 14 | 5 | 3.50 | 1.25 | SftpBrowse |
| `mobile.sftp.queueHint` | 4 | 14 | 6 | 3.50 | 1.50 | SftpBrowse |
| `mobile.transfer.title` | 4 | 14 | 6 | 3.50 | 1.50 | TransferQueue |
| `mobile.tools.gridQuick` | 4 | 14 | 5 | 3.50 | 1.25 | Tools |
| `mobile.tools.stepConfirm` | 2 | 7 | 2 | 3.50 | 1.00 | Tools |
| `mobile.tools.quickCmd` | 2 | 7 | 2 | 3.50 | 1.00 | Tools |
| `mobile.tools.pingMeasure` | 2 | 7 | 2 | 3.50 | 1.00 | Tools |
| `mobile.me.gateway` | 4 | 14 | 8 | 3.50 | 2.00 | Me |
| `mobile.me.syncUser` | 2 | 7 | 2 | 3.50 | 1.00 | Me |
| `mobile.me.version` | 2 | 7 | 2 | 3.50 | 1.00 | Me |
| `sftp.localList` | 3 | 10 | 5 | 3.33 | 1.67 | TerminalPage(SFTP) |
| `mobile.tools.macroName` | 3 | 10 | 6 | 3.33 | 2.00 | Tools |
| `term.hostEmpty` | 4 | 13 | 10 | 3.25 | 2.50 | TerminalPage |
| `mobile.me.skin` | 4 | 13 | 6 | 3.25 | 1.50 | Me |
| `mobile.me.checkUpdate` | 4 | 13 | 7 | 3.25 | 1.75 | Me |
| `sftp.fail` | 2 | 6 | 2 | 3.00 | 1.00 | TerminalPage(SFTP) |
| `kh.delete` | 2 | 6 | 2 | 3.00 | 1.00 | ConfigPage |
| `common.configBtn` | 2 | 6 | 2 | 3.00 | 1.00 | 跨页公共 |
| `term.direct` | 2 | 6 | 5 | 3.00 | 2.50 | TerminalPage |
| `sftp.upload` | 2 | 6 | 3 | 3.00 | 1.50 | TerminalPage(SFTP) |
| `sftp.localTitle` | 4 | 12 | 6 | 3.00 | 1.50 | TerminalPage(SFTP) |
| `mobile.common.cancel` | 2 | 6 | 2 | 3.00 | 1.00 | — |
| `mobile.hostList.new` | 2 | 3 | 6 | 1.50 | 3.00 | HostList |
| `mobile.hostList.stOnline` | 2 | 6 | 3 | 3.00 | 1.50 | HostList |
| `mobile.hostList.actDelete` | 2 | 6 | 2 | 3.00 | 1.00 | HostList |
| `mobile.hostList.delConfirm` | 2 | 6 | 2 | 3.00 | 1.00 | HostList |
| `mobile.hostEdit.fBootCmd` | 4 | 12 | 5 | 3.00 | 1.25 | HostEdit |
| `mobile.hostEdit.gwDirect` | 2 | 6 | 5 | 3.00 | 2.50 | HostEdit |
| `mobile.hostEdit.fpReject` | 2 | 6 | 2 | 3.00 | 1.00 | HostEdit |
| `mobile.lock.del` | 2 | 6 | 2 | 3.00 | 1.00 | Lock |
| `mobile.sftp.remotePanel` | 2 | 6 | 2 | 3.00 | 1.00 | SftpBrowse |
| `mobile.sftp.connected` | 3 | 9 | 3 | 3.00 | 1.00 | SftpBrowse |
| `mobile.sftp.actDelete` | 2 | 6 | 2 | 3.00 | 1.00 | SftpBrowse |
| `mobile.sftp.actCancel` | 2 | 6 | 2 | 3.00 | 1.00 | SftpBrowse |
| `mobile.sftp.propsTypeDir` | 2 | 6 | 2 | 3.00 | 1.00 | SftpBrowse |
| `mobile.transfer.stateError` | 2 | 6 | 2 | 3.00 | 1.00 | TransferQueue |
| `mobile.transfer.unknownSize` | 4 | 12 | 5 | 3.00 | 1.25 | TransferQueue |
| `mobile.transfer.actResume` | 2 | 6 | 2 | 3.00 | 1.00 | TransferQueue |
| `mobile.transfer.actCancel` | 2 | 6 | 2 | 3.00 | 1.00 | TransferQueue |
| `mobile.transfer.actRemove` | 2 | 6 | 2 | 3.00 | 1.00 | TransferQueue |
| `mobile.tools.del` | 2 | 6 | 2 | 3.00 | 1.00 | Tools |
| `mobile.tools.empty` | 4 | 12 | 5 | 3.00 | 1.25 | Tools |
| `mobile.tools.listTitle` | 4 | 12 | 6 | 3.00 | 1.50 | Tools |
| `mobile.me.keyAdd` | 2 | 6 | 4 | 3.00 | 2.00 | Me |
| `mobile.me.del` | 2 | 6 | 2 | 3.00 | 1.00 | Me |
| `mobile.me.cancel` | 2 | 6 | 2 | 3.00 | 1.00 | Me |
| `mobile.me.empty` | 4 | 12 | 5 | 3.00 | 1.25 | Me |
| `common.authMethod` | 4 | 11 | 5 | 2.75 | 1.25 | 跨页公共 |
| `mobile.hostEdit.fColor` | 4 | 11 | 5 | 2.75 | 1.25 | HostEdit |
| `mobile.tools.fwdHost` | 4 | 11 | 6 | 2.75 | 1.50 | Tools |
| `mobile.tools.fwdTargetPort` | 4 | 11 | 5 | 2.75 | 1.25 | Tools |
| `mobile.me.keys` | 4 | 11 | 4 | 2.75 | 1.00 | Me |
| `mobile.me.gwAuth` | 4 | 11 | 5 | 2.75 | 1.25 | Me |
| `cfg.usernameLabel` | 3 | 8 | 4 | 2.67 | 1.33 | ConfigPage/Index |
| `mobile.hostEdit.fUser` | 3 | 8 | 4 | 2.67 | 1.33 | HostEdit |
| `mobile.transfer.stateCanceled` | 3 | 8 | 3 | 2.67 | 1.00 | TransferQueue |
| `mobile.me.gwUser` | 3 | 8 | 4 | 2.67 | 1.33 | Me |
| `sftp.done` | 4 | 10 | 7 | 2.50 | 1.75 | TerminalPage(SFTP) |
| `term.connMode` | 4 | 10 | 5 | 2.50 | 1.25 | TerminalPage |
| `term.passphrase` | 4 | 10 | 5 | 2.50 | 1.25 | TerminalPage |
| `cfg.fetchListBtn` | 4 | 10 | 7 | 2.50 | 1.75 | ConfigPage/Index |
| `mobile.tab.hosts` | 2 | 5 | 3 | 2.50 | 1.50 | Index(TabNav) |
| `mobile.tab.tools` | 2 | 5 | 2 | 2.50 | 1.00 | Index(TabNav) |
| `mobile.hostList.actClone` | 2 | 5 | 2 | 2.50 | 1.00 | HostList |
| `mobile.hostEdit.grpBasic` | 2 | 5 | 2 | 2.50 | 1.00 | HostEdit |
| `mobile.hostEdit.fGroup` | 2 | 5 | 2 | 2.50 | 1.00 | HostEdit |
| `mobile.me.themeLight` | 2 | 5 | 3 | 2.50 | 1.50 | Me |
| `mobile.sftp.actMkdir` | 4 | 10 | 4 | 2.50 | 1.00 | SftpBrowse |
| `mobile.sftp.mkdirTitle` | 4 | 10 | 4 | 2.50 | 1.00 | SftpBrowse |
| `mobile.transfer.speed` | 2 | 5 | 2 | 2.50 | 1.00 | TransferQueue |
| `mobile.transfer.actPause` | 2 | 5 | 4 | 2.50 | 2.00 | TransferQueue |
| `mobile.transfer.actRetry` | 2 | 5 | 3 | 2.50 | 1.50 | TransferQueue |
| `mobile.tools.title` | 2 | 5 | 2 | 2.50 | 1.00 | Tools |
| `mobile.tools.fwdLocalPort` | 4 | 10 | 5 | 2.50 | 1.25 | Tools |
| `mobile.tools.macroSteps` | 2 | 5 | 2 | 2.50 | 1.00 | Tools |
| `mobile.tools.bcNone` | 2 | 5 | 3 | 2.50 | 1.50 | Tools |
| `mobile.tools.pingMeasuring` | 4 | 10 | 5 | 2.50 | 1.25 | Tools |
| `mobile.me.syncNever` | 2 | 5 | 2 | 2.50 | 1.00 | Me |
| `mobile.me.pgThemeLight` | 2 | 5 | 3 | 2.50 | 1.50 | Me |
| `mobile.me.skinLight` | 2 | 5 | 3 | 2.50 | 1.50 | Me |
| `mobile.me.about` | 2 | 5 | 2 | 2.50 | 1.00 | Me |
| `kh.deleted` | 3 | 7 | 3 | 2.33 | 1.00 | ConfigPage |
| `mobile.sftp.toastLocalDeleted` | 3 | 7 | 3 | 2.33 | 1.00 | SftpBrowse |
| `mobile.transfer.removed` | 3 | 7 | 3 | 2.33 | 1.00 | TransferQueue |
| `mobile.tools.deleted` | 3 | 7 | 3 | 2.33 | 1.00 | Tools |
| `mobile.me.deleted2` | 3 | 7 | 3 | 2.33 | 1.00 | Me |
| `sftp.savedTo` | 4 | 8 | 9 | 2.00 | 2.25 | TerminalPage(SFTP) |
| `kh.clear` | 4 | 9 | 6 | 2.25 | 1.50 | ConfigPage |
| `mobile.hostEdit.fpBodyHost` | 4 | 9 | 5 | 2.25 | 1.25 | HostEdit |
| `mobile.tools.knockFire` | 4 | 9 | 6 | 2.25 | 1.50 | Tools |
| `mobile.me.khClear` | 4 | 9 | 6 | 2.25 | 1.50 | Me |
| `mobile.me.syncLast` | 4 | 9 | 7 | 2.25 | 1.75 | Me |
| `mobile.me.checking` | 4 | 9 | 5 | 2.25 | 1.25 | Me |
| `sftp.pathLabel` | 2 | 4 | 2 | 2.00 | 1.00 | TerminalPage(SFTP) |
| `sftp.loading` | 4 | 8 | 7 | 2.00 | 1.75 | TerminalPage(SFTP) |
| `common.gotIt` | 3 | 6 | 2 | 2.00 | 0.67 | 跨页公共 |
| `term.host` | 2 | 4 | 3 | 2.00 | 1.50 | TerminalPage |
| `term.port` | 2 | 4 | 2 | 2.00 | 1.00 | TerminalPage |
| `term.user` | 2 | 4 | 3 | 2.00 | 1.50 | TerminalPage |
| `term.error` | 4 | 8 | 5 | 2.00 | 1.25 | TerminalPage |
| `sftp.uploadDone` | 4 | 8 | 6 | 2.00 | 1.50 | TerminalPage(SFTP) |
| `mobile.tab.me` | 2 | 2 | 4 | 1.00 | 2.00 | Index(TabNav) |
| `mobile.hostList.notePrefix` | 3 | 6 | 4 | 2.00 | 1.33 | HostList |
| `mobile.hostList.actEdit` | 2 | 4 | 2 | 2.00 | 1.00 | HostList |
| `mobile.hostEdit.grpAuth` | 2 | 4 | 2 | 2.00 | 1.00 | HostEdit |
| `mobile.hostEdit.fName` | 2 | 4 | 2 | 2.00 | 1.00 | HostEdit |
| `mobile.hostEdit.fHost` | 2 | 4 | 3 | 2.00 | 1.50 | HostEdit |
| `mobile.hostEdit.fPort` | 2 | 4 | 2 | 2.00 | 1.00 | HostEdit |
| `mobile.hostEdit.fNote` | 2 | 4 | 2 | 2.00 | 1.00 | HostEdit |
| `mobile.hostEdit.showPass` | 2 | 4 | 2 | 2.00 | 1.00 | HostEdit |
| `mobile.hostEdit.hidePass` | 2 | 4 | 3 | 2.00 | 1.50 | HostEdit |
| `mobile.hostEdit.btnSave` | 2 | 4 | 2 | 2.00 | 1.00 | HostEdit |
| `mobile.me.themeDark` | 2 | 4 | 2 | 2.00 | 1.00 | Me |
| `mobile.sftp.loading` | 4 | 8 | 7 | 2.00 | 1.75 | SftpBrowse |
| `mobile.sftp.actRename` | 3 | 6 | 6 | 2.00 | 2.00 | SftpBrowse |
| `mobile.sftp.renameTitle` | 3 | 6 | 6 | 2.00 | 2.00 | SftpBrowse |
| `mobile.sftp.namePh` | 2 | 4 | 2 | 2.00 | 1.00 | SftpBrowse |
| `mobile.sftp.propsSize` | 2 | 4 | 2 | 2.00 | 1.00 | SftpBrowse |
| `mobile.sftp.propsMtime` | 4 | 8 | 5 | 2.00 | 1.25 | SftpBrowse |
| `mobile.sftp.propsType` | 2 | 4 | 2 | 2.00 | 1.00 | SftpBrowse |
| `mobile.sftp.propsTypeFile` | 2 | 4 | 2 | 2.00 | 1.00 | SftpBrowse |
| `mobile.transfer.stateQueued` | 3 | 6 | 4 | 2.00 | 1.33 | TransferQueue |
| `mobile.transfer.statePaused` | 3 | 6 | 4 | 2.00 | 1.33 | TransferQueue |
| `mobile.tools.back` | 2 | 4 | 2 | 2.00 | 1.00 | Tools |
| `mobile.tools.save` | 2 | 4 | 2 | 2.00 | 1.00 | Tools |
| `mobile.tools.down` | 2 | 4 | 3 | 2.00 | 1.50 | Tools |
| `mobile.tools.fwdName` | 2 | 4 | 2 | 2.00 | 1.00 | Tools |
| `mobile.tools.stepSend` | 2 | 4 | 2 | 2.00 | 1.00 | Tools |
| `mobile.tools.addStep` | 4 | 8 | 5 | 2.00 | 1.25 | Tools |
| `mobile.tools.pingHost` | 2 | 4 | 3 | 2.00 | 1.50 | Tools |
| `mobile.tools.pingPort` | 2 | 4 | 2 | 2.00 | 1.00 | Tools |
| `mobile.me.title` | 2 | 2 | 4 | 1.00 | 2.00 | Me |
| `mobile.me.back` | 2 | 4 | 2 | 2.00 | 1.00 | Me |
| `mobile.me.gwSave` | 2 | 4 | 2 | 2.00 | 1.00 | Me |
| `mobile.me.syncPush` | 2 | 4 | 2 | 2.00 | 1.00 | Me |
| `mobile.me.syncPull` | 2 | 4 | 1 | 2.00 | 0.50 | Me |
| `mobile.me.syncSave` | 2 | 4 | 2 | 2.00 | 1.00 | Me |
| `mobile.me.pgThemeDark` | 2 | 4 | 2 | 2.00 | 1.00 | Me |
| `mobile.me.themeSet` | 4 | 8 | 5 | 2.00 | 1.25 | Me |
| `mobile.me.keyName` | 2 | 4 | 2 | 2.00 | 1.00 | Me |
| `mobile.me.passphrasePh` | 4 | 8 | 5 | 2.00 | 1.25 | Me |
## zh-TW 长度抽查（与 zh 近似性验证）

| key | zh | zh-TW | 长度差 |
|---|---|---|---|
| `common.connect` | 2 | 2 | +0 |
| `cfg.saveBtn` | 7 | 7 | +0 |
| `mobile.hostEdit.fpTitle` | 19 | 19 | +0 |
| `mobile.tools.gridForward` | 4 | 5 | +1 |
| `mobile.me.sync` | 13 | 13 | +0 |
| `term.reconnectIn` | 25 | 27 | +2 |
| `gw.hintAuthPlaceholderDenied` | 57 | 59 | +2 |

结论：zh-TW 与 zh 长度差在 ±2 字符/词内（繁体字形等宽、词序一致），不单独列入风险。

## §5.5 组件适配抽查（5 个最高风险 key · 只报告不改页面代码）

抽查对象 = 清单 A 中跨端共用、且出现在高频交互路径的 5 个 key，核对鸿蒙页面代码的 maxLines/ellipsis 是否按 §5.5 组件规则就位：

| # | key | en 长度/倍率 | 抽查位置 | 结论 |
|---|---|---|---|---|
| 1 | `cfg.tlsNote` | 182 / 3.37× | `ConfigPage.ets:460` 裸 `Text` 无 maxLines | ⚠ **发现**：违反 §5.5「禁止裸用 Text 不设 maxLines」。en 下约 5–7 行说明文字会把「保存并进入终端」按钮区上推；页面为纵排 Column，需确认可滚动或补 `maxLines` + ellipsis（建议后续里程碑修） |
| 2 | `kh.empty` | 76 / 3.80× | `ConfigPage.ets:482` 裸 `Text` 无 maxLines | ⚠ 轻微：同上违反封装规则；空态提示独立行可自然换行，实际风险低 |
| 3 | `mobile.tools.bcEmpty` | 107 / 3.45× | `Tools.ets:1112` `EText lines:4` | ✓ 规则就位（4 行 + ellipsis 内建）；en 107 字符约 4–5 行，尾部括注会被截断，提示性文案可接受 |
| 4 | `mobile.hostEdit.fpFirst` | 91 / 4.33× | `HostEdit.ets:607-611` `Text maxLines(3)+ellipsis` | ✓ 结构就位但 ⚠ **偏紧**：en 91 字符约 4 行，3 行截断可能切掉「capture and trust」关键语义，建议 4 行或缩短 en 措辞（记录，不改代码） |
| 5 | `mobile.sftp.toastNeedSession` | 52 / 4.00× | `SftpBrowse.ets:522` `EText lines:2` | ✓ 符合 §5.5「Toast 2 行上限」；en 52 字符 @13sp 360dp 宽 2 行可容，边界安全 |

补充：`mobile.hostEdit.knockNote`（83 / 3.77×）`HostEdit.ets:460` 裸 `Text` 无 maxLines，与 #1/#2 同类封装缺口，一并记录。

**汇总**：5/5 组件层 ellipsis 语义可用，其中 3 处为「裸 Text 违反 §5.5 封装规则」的存量缺口（tlsNote/knockNote/kh.empty），1 处 maxLines 偏紧（fpFirst）；本次 i18n 管线只报告不修页面代码，建议随 §5.5 验收走查（M1 四语截图）统一处理。
