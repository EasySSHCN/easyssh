/* E1-E5 增强新增 UI 文案 · 四语言词条（zh/en/de/fr）。
 *
 * 工程现状：既有页面文案为硬编码中文、无 i18n 资源目录体系（仅 base/element 3 条系统词条）。
 * 本文件为「本次新增界面」（TerminalPage SFTP 面板 + ConfigPage 已信任主机区块）提供
 * 四语言轻量词条表：默认跟随系统语言（@ohos.i18n getSystemLanguage），未知语言回退 en。
 * 存量文案不动（避免单方面引入不完整 i18n 基建影响回归）；后续全工程 i18n 化可直接复用本表。
 */

import { i18n } from '@kit.LocalizationKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

const TAG = 'easyssh-i18n';

type Lang = 'zh' | 'en' | 'de' | 'fr';

type Dict = Record<string, string>;

const ZH: Dict = {
  'sftp.title': 'SFTP 文件',
  'sftp.pathLabel': '路径',
  'sftp.pathPlaceholder': '远端路径，如 /etc',
  'sftp.ls': '列目录',
  'sftp.download': '下载',
  'sftp.empty': '暂无条目（先列目录）',
  'sftp.loading': '…读取中',
  'sftp.done': '下载完成',
  'sftp.fail': '失败',
  'sftp.notOpen': '未连接',
  'sftp.savedTo': '已保存到',
  'kh.title': '已信任主机（known_hosts）',
  'kh.empty': '暂无已信任主机（连接成功后自动采集指纹）',
  'kh.delete': '删除',
  'kh.clear': '清空全部',
  'kh.deleted': '已删除',
  'kh.cleared': '已清空全部指纹',
};

const EN: Dict = {
  'sftp.title': 'SFTP Files',
  'sftp.pathLabel': 'Path',
  'sftp.pathPlaceholder': 'Remote path, e.g. /etc',
  'sftp.ls': 'List',
  'sftp.download': 'Download',
  'sftp.empty': 'No entries (list a directory first)',
  'sftp.loading': '…loading',
  'sftp.done': 'Downloaded',
  'sftp.fail': 'failed',
  'sftp.notOpen': 'not connected',
  'sftp.savedTo': 'Saved to',
  'kh.title': 'Trusted hosts (known_hosts)',
  'kh.empty': 'No trusted hosts yet (fingerprints are captured on first successful connect)',
  'kh.delete': 'Delete',
  'kh.clear': 'Clear all',
  'kh.deleted': 'Deleted',
  'kh.cleared': 'All fingerprints cleared',
};

const DE: Dict = {
  'sftp.title': 'SFTP-Dateien',
  'sftp.pathLabel': 'Pfad',
  'sftp.pathPlaceholder': 'Remote-Pfad, z. B. /etc',
  'sftp.ls': 'Auflisten',
  'sftp.download': 'Herunterladen',
  'sftp.empty': 'Keine Einträge (zuerst Verzeichnis listen)',
  'sftp.loading': '…lädt',
  'sftp.done': 'Heruntergeladen',
  'sftp.fail': 'fehlgeschlagen',
  'sftp.notOpen': 'nicht verbunden',
  'sftp.savedTo': 'Gespeichert unter',
  'kh.title': 'Vertrauenswürdige Hosts (known_hosts)',
  'kh.empty': 'Noch keine vertrauenswürdigen Hosts (Fingerprints werden beim ersten erfolgreichen Verbinden erfasst)',
  'kh.delete': 'Löschen',
  'kh.clear': 'Alle löschen',
  'kh.deleted': 'Gelöscht',
  'kh.cleared': 'Alle Fingerprints gelöscht',
};

const FR: Dict = {
  'sftp.title': 'Fichiers SFTP',
  'sftp.pathLabel': 'Chemin',
  'sftp.pathPlaceholder': 'Chemin distant, ex. /etc',
  'sftp.ls': 'Lister',
  'sftp.download': 'Télécharger',
  'sftp.empty': 'Aucune entrée (liste un répertoire d\u2019abord)',
  'sftp.loading': '…chargement',
  'sftp.done': 'Téléchargé',
  'sftp.fail': 'échec',
  'sftp.notOpen': 'non connecté',
  'sftp.savedTo': 'Enregistré sous',
  'kh.title': 'Hôtes de confiance (known_hosts)',
  'kh.empty': 'Aucun hôte de confiance (l\u2019empreinte est capturée à la première connexion réussie)',
  'kh.delete': 'Supprimer',
  'kh.clear': 'Tout effacer',
  'kh.deleted': 'Supprimé',
  'kh.cleared': 'Toutes les empreintes effacées',
};

const DICTS: Record<string, Dict> = { zh: ZH, en: EN, de: DE, fr: FR };

let cachedLang: Lang | null = null;

/** 系统语言 → 词条语言（zh/de/fr 精确前缀匹配，其余回退 en） */
function detectLang(): Lang {
  if (cachedLang !== null) {
    return cachedLang;
  }
  let lang: Lang = 'en';
  try {
    const sys = i18n.System.getSystemLanguage();
    if (sys.startsWith('zh')) {
      lang = 'zh';
    } else if (sys.startsWith('de')) {
      lang = 'de';
    } else if (sys.startsWith('fr')) {
      lang = 'fr';
    }
  } catch (e) {
    hilog.warn(0, TAG, 'getSystemLanguage failed: %{public}s', (e as Error).message);
  }
  cachedLang = lang;
  return lang;
}

/** 取词条；未知键回退 zh 词条（开发期可见，避免 UI 空白） */
export function t(key: string): string {
  const lang = detectLang();
  const d = DICTS[lang];
  if (d !== undefined && d[key] !== undefined) {
    return d[key];
  }
  const z = DICTS['zh'];
  return z[key] !== undefined ? z[key] : key;
}
