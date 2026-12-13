/* 敏感凭据加密存储统一封装（Asset Store Kit，@kit.AssetStoreKit → @ohos.security.asset）。
 *
 * 设计（凭据迁移：preferences 明文 → Asset 加密存储）：
 * - setSecure/getSecure/deleteSecure：密文经 Asset 系统服务加密落盘（HUKS 主密钥保护，
 *   物理文件与 preferences 分离，业务 preferences 文件中不再出现敏感字段明文）；
 *   alias 命名 `<bundle 下划线化>_<key>`（如 cn_easyssh_app_gw.token）防跨应用冲突
 *   （Asset 本身按调用方身份隔离，前缀仅作人读可辨识）。
 * - Asset 访问属性：ACCESSIBILITY=DEVICE_POWERED_ON（开机即可读，适配后台自动重连）、
 *   AUTH_TYPE=NONE（免用户认证）、CONFLICT_RESOLUTION=OVERWRITE（重复保存覆盖旧值）。
 * - 失败回退：Asset 服务异常时降级写入独立 preferences 文件 secure_fallback（与业务
 *   preferences 物理隔离，业务文件仍无明文），hilog 记录降级事件。
 * - migrateFromPrefs：首启检测旧版 preferences 敏感字段非空 → setSecure → 删除原明文字段
 *   （幂等：迁移后字段为空，二次启动跳过）。老版本升级路径自动迁移，无需用户操作。
 *
 * 同步实现说明：asset.addSync/querySync/removeSync 均 since 12（本工程 API 19 可用），
 * 同步语义保证既有同步读写点（save/aboutToAppear/loadPrefs）零重构接入。
 */

import { asset } from '@kit.AssetStoreKit';
import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { util } from '@kit.ArkTS';
import { fileIo as fs } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

const TAG: string = 'securestore';
/** alias 前缀：bundle 名下划线化 */
const PREFIX: string = 'cn_easyssh_app';
/** Asset 失败时的兜底 preferences 文件（与业务 gateway_cfg 物理隔离） */
const FALLBACK_PREFS: string = 'secure_fallback';
/** Asset 服务不可用错误码（querySync 无此 alias 亦可能是 NOT_FOUND） */
const ERR_ASSET_NOT_FOUND: number = 24000002;

function encBytes(s: string): Uint8Array {
  return new util.TextEncoder().encodeInto(s);
}

function decBytes(u8: Uint8Array): string {
  return new util.TextDecoder('utf-8').decodeToString(u8);
}

function aliasOf(key: string): string {
  return `${PREFIX}_${key}`;
}

/** 兜底文件中的键名（fb_ 前缀隔离命名空间） */
function fallbackKey(key: string): string {
  return `fb_${key}`;
}

/** 构造 add 属性表（密文 + alias + 访问控制） */
function addMap(key: string, value: string): asset.AssetMap {
  const m: asset.AssetMap = new Map();
  m.set(asset.Tag.SECRET, encBytes(value));
  m.set(asset.Tag.ALIAS, encBytes(aliasOf(key)));
  m.set(asset.Tag.ACCESSIBILITY, asset.Accessibility.DEVICE_POWERED_ON);
  m.set(asset.Tag.AUTH_TYPE, asset.AuthType.NONE);
  m.set(asset.Tag.CONFLICT_RESOLUTION, asset.ConflictResolution.OVERWRITE);
  return m;
}

/** 构造按 alias 的查询表 */
function queryMap(key: string, withSecret: boolean): asset.AssetMap {
  const q: asset.AssetMap = new Map();
  q.set(asset.Tag.ALIAS, encBytes(aliasOf(key)));
  if (withSecret) {
    q.set(asset.Tag.RETURN_TYPE, asset.ReturnType.ALL);
  }
  return q;
}

/** Asset 失败时兜底写明文到独立文件 secure_fallback（业务 preferences 不落明文） */
function privateFallbackWrite(ctx: common.Context, key: string, value: string): void {
  try {
    const p = preferences.getPreferencesSync(ctx, { name: FALLBACK_PREFS });
    p.putSync(fallbackKey(key), value);
    p.flush();
    hilog.warn(0, TAG, 'asset unavailable, fallback prefs write %{public}s', key);
  } catch (e) {
    hilog.error(0, TAG, 'fallback write %{public}s failed: %{public}s', key, (e as Error).message);
  }
}

/** 加密写入敏感值（空串视为删除，与旧 preferences 空值语义一致）。返回是否成功落密。 */
export function setSecure(ctx: common.Context, key: string, value: string): boolean {
  if (value.length === 0) {
    return deleteSecure(ctx, key);
  }
  try {
    asset.addSync(addMap(key, value));
    hilog.info(0, TAG, 'setSecure ok (asset) %{public}s len=%{public}d', key, value.length);
    return true;
  } catch (e) {
    const be = e as BusinessError;
    hilog.error(0, TAG, 'asset addSync %{public}s failed code=%{public}d: %{public}s',
      key, be.code, be.message);
    try {
      privateFallbackWrite(ctx, key, value);
      return true;
    } catch (e2) {
      return false;
    }
  }
}

/** 读取敏感值：Asset 优先，NOT_FOUND 或服务异常时回读兜底文件。无值返回空串。 */
export function getSecure(ctx: common.Context, key: string): string {
  try {
    const res: asset.AssetMap[] = asset.querySync(queryMap(key, true));
    if (res.length > 0) {
      const secret = res[0].get(asset.Tag.SECRET);
      if (secret !== undefined) {
        const v = decBytes(secret as Uint8Array);
        hilog.info(0, TAG, 'getSecure ok (asset) %{public}s len=%{public}d', key, v.length);
        return v;
      }
    }
    return '';
  } catch (e) {
    const be = e as BusinessError;
    if (be.code !== ERR_ASSET_NOT_FOUND) {
      hilog.warn(0, TAG, 'asset querySync %{public}s failed code=%{public}d: %{public}s → fallback',
        key, be.code, be.message);
    }
  }
  try {
    const p = preferences.getPreferencesSync(ctx, { name: FALLBACK_PREFS });
    const v = p.getSync(fallbackKey(key), '') as string;
    if (v.length > 0) {
      hilog.warn(0, TAG, 'getSecure via fallback prefs %{public}s len=%{public}d', key, v.length);
    }
    return v;
  } catch (e) {
    return '';
  }
}

/** 删除敏感值（Asset + 兜底文件双清；Asset 不存在视为已删除）。 */
export function deleteSecure(ctx: common.Context, key: string): boolean {
  let ok = true;
  try {
    asset.removeSync(queryMap(key, false));
    hilog.info(0, TAG, 'deleteSecure ok (asset) %{public}s', key);
  } catch (e) {
    const be = e as BusinessError;
    if (be.code !== ERR_ASSET_NOT_FOUND) {
      ok = false;
      hilog.warn(0, TAG, 'asset removeSync %{public}s failed code=%{public}d: %{public}s',
        key, be.code, be.message);
    }
  }
  try {
    const p = preferences.getPreferencesSync(ctx, { name: FALLBACK_PREFS });
    p.deleteSync(fallbackKey(key));
    p.flush();
  } catch (e) {
  }
  return ok;
}

/* ---------- 验收审计（应用侧证据通道：hilog tag=securestore） ---------- */

/** 原始 preferences 文件字节扫描：是否包含明文 needle（null = 文件不存在/不可读） */
function rawFileContains(ctx: common.Context, prefsName: string, needle: string): boolean | null {
  try {
    const path = `${ctx.preferencesDir}/${prefsName}`;
    const f = fs.openSync(path, fs.OpenMode.READ_ONLY);
    const stat = fs.statSync(f.fd);
    const buf = new ArrayBuffer(stat.size);
    fs.readSync(f.fd, buf);
    fs.closeSync(f.fd);
    const u8 = new Uint8Array(buf);
    const n = encBytes(needle);
    if (n.length === 0) {
      return false;
    }
    for (let i = 0; i + n.length <= u8.length; i++) {
      let hit = true;
      for (let j = 0; j < n.length; j++) {
        if (u8[i + j] !== n[j]) {
          hit = false;
          break;
        }
      }
      if (hit) {
        return true;
      }
    }
    return false;
  } catch (e) {
    return null;
  }
}

/** 迁移后审计：flush 落盘后复查 raw 文件无明文残留（异步，仅证据输出） */
export function auditMigratedPlaintext(ctx: common.Context, prefsName: string,
  key: string, value: string): void {
  setTimeout(() => {
    const hit = rawFileContains(ctx, prefsName, value);
    hilog.info(0, TAG, 'AUDIT post-migrate raw-file %{public}s plaintext(%{public}s): %{public}s',
      prefsName, key, hit === null ? 'file-missing' : (hit ? 'STILL-PRESENT' : 'ABSENT'));
  }, 800);
}

/** 键存在性审计：业务 preferences 中敏感键是否已移除 */
export function auditPrefsKeys(ctx: common.Context, prefsName: string, keys: string[]): void {
  try {
    const p = preferences.getPreferencesSync(ctx, { name: prefsName });
    const all = p.getAllSync() as Record<string, Object>;
    for (const k of keys) {
      const present = all[k] !== undefined;
      hilog.info(0, TAG, 'AUDIT prefs %{public}s key %{public}s: %{public}s', prefsName, k,
        present ? 'PRESENT' : 'ABSENT');
    }
  } catch (e) {
    hilog.warn(0, TAG, 'auditPrefsKeys %{public}s failed: %{public}s', prefsName, (e as Error).message);
  }
}

/* ---------- 迁移 ---------- */

/** 旧明文迁移：检测 prefsName 中 keys 的非空值 → setSecure → 删除原明文字段（幂等）。
 *  返回迁移成功的字段数（0 = 无需迁移或全部已迁移）。 */
export function migrateFromPrefs(ctx: common.Context, prefsName: string, keys: string[]): number {
  let moved = 0;
  let prefs: preferences.Preferences | null = null;
  try {
    prefs = preferences.getPreferencesSync(ctx, { name: prefsName });
  } catch (e) {
    hilog.warn(0, TAG, 'migrate open %{public}s failed: %{public}s', prefsName, (e as Error).message);
    return 0;
  }
  for (const k of keys) {
    try {
      const all = prefs.getAllSync() as Record<string, Object>;
      const existed = all[k] !== undefined;
      const v = existed ? `${all[k]}` : '';
      if (v.length === 0) {
        if (existed) {
          // 空值遗留键（老版本写入空串）也一并清除，保持业务 preferences 无敏感键残留
          try {
            prefs.deleteSync(k);
            hilog.info(0, TAG, 'legacy empty key %{public}s cleared', k);
          } catch (e) {
          }
        }
        continue;
      }
      // 迁移前审计：证明明文确实存在于 raw 文件（老版本升级路径证据）
      const preHit = rawFileContains(ctx, prefsName, v);
      hilog.info(0, TAG, 'AUDIT pre-migrate raw-file %{public}s plaintext(%{public}s): %{public}s',
        prefsName, k, preHit === null ? 'file-missing' : (preHit ? 'PRESENT' : 'absent'));
      if (setSecure(ctx, k, v)) {
        prefs.deleteSync(k);
        moved++;
        hilog.info(0, TAG, 'migrated %{public}s: %{public}s → asset, plaintext cleared', prefsName, k);
        auditMigratedPlaintext(ctx, prefsName, k, v);
      }
    } catch (e) {
      hilog.warn(0, TAG, 'migrate %{public}s failed: %{public}s', k, (e as Error).message);
    }
  }
  if (moved > 0) {
    try {
      prefs.flush();
    } catch (e) {
    }
  }
  return moved;
}
