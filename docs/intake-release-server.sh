#!/usr/bin/env bash
# intake-release.sh 鈥斺€?鎺ユ敹寮€鍙戞満浜や粯鐨勫彂甯冩暟鎹苟瀹屾垚瀹樼綉鍙戝竷锛堟湰鏈哄彂甯冩祦绋嬪敮涓€鍏ュ彛锛?#
# 鐢ㄦ硶: bash tools/intake-release.sh <浜や粯鐩綍>
#
# 浜や粯鐩綍蹇呴』鍖呭惈锛堝懡鍚嶅浐瀹氾紝鐗堟湰鍙?<ver> 鑷姩璇嗗埆锛?
#   EasySSH-<ver>.exe                            NSIS 鍗曟枃浠跺紩瀵煎畨瑁呭櫒
#   EasySSH-<ver>-update.exe                     瑁?MSVC exe锛堝湪绾垮崌绾у姞瀵嗚浇鑽凤級
#   EasySSH-<ver>-portable.exe                   瑁?MSVC exe锛堜笅杞介〉渚挎惡鐗堬級
#   EasySSH-<ver>-win32-x64-portable.zip         渚挎惡 zip锛堝唴鍚?EasySSH.exe锛?#   README.md                                    EasySSH 浠撳簱 README锛堝凡鍚?### v<ver> 鏇存柊鍘嗗彶灏忚妭锛?# 鍙€?
#   features.html                                瀹樼綉鍔熻兘鎬昏椤碉紙鑻ユ湰鐗堝姛鑳芥湁鍙樺寲锛?#
# 鎵ц: 鍙戝竷鍓嶇姸鎬佸揩鐓?鈫?钀戒綅浜х墿 鈫?鎹?README 鈫?鍔熻兘椤垫鏌?鈫?sync.js 鈫?鑷 鈫?鏍￠獙 latestVersion
# v5.1.6: 浠讳綍钀戒綅鍔ㄤ綔鍓嶅厛蹇収銆屽彂甯冨墠鐘舵€併€嶅埌 rollback/snapshot-v<ver>-<鏃堕棿鎴?/
# 锛坰ite-data.json / SHA256SUMS / features.html / en/features.html / README.md / meta锛夛紝
# 閰嶅悎 tools/rollback-release.sh 鍙竴閿洖婊氬埌鍙戝竷鍓嶇増鏈€?set -euo pipefail
IN="${1:?鐢ㄦ硶: intake-release.sh <浜や粯鐩綍>}"
[ -d "$IN" ] || { echo "!! 浜や粯鐩綍涓嶅瓨鍦? $IN"; exit 1; }

SITE=/opt/dsh/workspace/easyssh-site
APP=/opt/dsh/workspace/EasySSH
RB="$SITE/rollback"

EXE=$(ls "$IN"/EasySSH-*.exe 2>/dev/null | grep -v -- -update.exe | grep -v -- -portable.exe | head -1) || true
UPD=$(ls "$IN"/EasySSH-*-update.exe 2>/dev/null | head -1) || true
PORT=$(ls "$IN"/EasySSH-*-portable.exe 2>/dev/null | head -1) || true
ZIPF=$(ls "$IN"/EasySSH-*-win32-x64-portable.zip 2>/dev/null | head -1) || true
VER=$(basename "${UPD:-${EXE:-}}" | grep -oP 'EasySSH-\K[0-9]+(\.[0-9]+)*' || true)
[ -n "$VER" ] || { echo "!! 鏃犳硶浠庝氦浠樻枃浠跺悕璇嗗埆鐗堟湰鍙?; exit 1; }
echo "==> 鐗堟湰 v$VER"

for f in "$EXE" "$UPD" "$PORT" "$ZIPF" "$IN/README.md"; do
  [ -f "$f" ] || { echo "!! 缂哄皯浜や粯鏂囦欢: $f"; exit 1; }
done
grep -q "^### v$VER " "$IN/README.md" || { echo "!! README.md 缂哄皯 ### v$VER 鏇存柊鍘嗗彶灏忚妭锛堝畼缃?changelog/鍗囩骇 notes 鐨勬潈濞佹簮锛?; exit 1; }

# ==> [0/5] v5.1.6 鍙戝竷鍓嶇姸鎬佸揩鐓э紙鍥炴粴渚濇嵁锛涘揩鐓уけ璐ヤ笉闃绘柇鍙戝竷鈥斺€斿洖婊氫负灏藉姏鑰屼负锛?PREV=$(python3 -c "import json;print(json.load(open('$SITE/site/data/site-data.json'))['latestVersion'])" 2>/dev/null || echo unknown)
SNAP="$RB/snapshot-v$VER-$(date +%Y%m%d-%H%M%S)"
mkdir -p "$SNAP" 2>/dev/null || SNAP=""
if [ -n "$SNAP" ]; then
  cp -f "$SITE/site/data/site-data.json" "$SNAP/site-data.json" 2>/dev/null || true
  cp -f "$SITE/site/downloads/SHA256SUMS" "$SNAP/SHA256SUMS" 2>/dev/null || true
  cp -f "$SITE/site/features.html" "$SNAP/features.html" 2>/dev/null || true
  cp -f "$SITE/site/en/features.html" "$SNAP/en.features.html" 2>/dev/null || true
  cp -f "$APP/README.md" "$SNAP/README.md" 2>/dev/null || true
  printf 'newVersion=%s\npreviousVersion=%s\ntakenAt=%s\n' "$VER" "$PREV" "$(date -Is)" > "$SNAP/meta"
  # 鍙繚鐣欐渶杩?5 浠藉揩鐓э紙鎸夌洰褰曞悕鏃堕棿鎴虫帓搴忥紝鍒犳渶鏃э級
  ls -1d "$RB"/snapshot-v* 2>/dev/null | sort | head -n -5 | while read -r old; do rm -rf "$old"; done
  echo "==> [0/5] 鍙戝竷鍓嶅揩鐓у凡淇濆瓨: $(basename "$SNAP") (鍙戝竷鍓嶇増鏈?v$PREV)"
else
  echo "鈿?蹇収鐩綍鍒涘缓澶辫触鈥斺€旀湰娆″彂甯冨皢鏃犺嚜鍔ㄥ洖婊氫緷鎹?
fi

echo "==> [1/5] 钀戒綅浜х墿"
# v4.3.8 濂戠害鍙樻洿(2026-11-03):鍘婚櫎 dist/release 涓浆灞傗€斺€?# 浜х墿淇濈暀鍦?incoming/v<ver>/ 浜や粯鐩綍,sync.js 鐩存帴鎵弿 incoming 璇诲彇;
# 浠?README.md 浠嶈惤浣?EasySSH/(瀹樼綉鏁版嵁鏉冨▉婧愪笉鍙?;浜や粯鐨勬簮鐮佸寘鐩存帴杩?site/downloads
# v4.3.8:婧愮爜鍖呮敼鐢卞紑鍙戞満鏋勫缓浜や粯,浼樺厛浣跨敤浜や粯鐗?鍚﹀垯 sync.js 灏嗕粠鏈満 easyssh4 鏍戦噸鏂版墦鍖?
if [ -f "$IN/EasySSH-$VER-source.zip" ]; then
  cp -f "$IN/EasySSH-$VER-source.zip" "$SITE/site/downloads/EasySSH-$VER-source.zip"
  echo "    宸茬敤浜や粯鐨勬簮鐮佸寘鏇存柊 site/downloads"
fi
cp -f "$IN/README.md" "$APP/README.md"
cp -f "$EXE"  "$SITE/site/downloads/EasySSH-$VER.exe"

# ==> [1.5/5] easyssh-gateway 閮ㄧ讲濂椾欢钀戒綅锛圧-20261120-009锛涘彲閫変氦浠橈級
# 鍙ｅ緞锛堥噸瑕侊紝鍕挎敼锛?
#   * 浠呫€岃惤浣?+ SHA256 鏍￠獙銆嶏細鏂颁簩杩涘埗鍐欏叆 /opt/dsh/workspace/easyssh-gateway/releases/v<ver>/锛?#     鐜扮綉杩愯鐩綍锛坈urrent/銆乧onfig.toml銆佸瘑閽ユ枃浠躲€乶ginx 涓夋潯绮剧‘璺敱锛変竴寰嬩笉鍔紱
#   * **涓嶈嚜鍔ㄩ噸鍚綉鍏虫湇鍔?*鈥斺€旈伩鍏嶈浼ょ嚎涓?SSH 闅ч亾浼氳瘽锛?#   * 鏇存柊鐢熸晥鐢辫繍缁翠細璇濇寜 docs/HANDOFF-server.md銆岀綉鍏抽儴缃?鏇存柊/鍥炴粴濂戠害銆嶇珷鑺傛墜鍔ㄦ墽琛?#     锛堝垏鎹?current 杞摼/澶嶅埗 + systemctl restart easyssh-gateway锛夛紱
#   * 钀戒綅鍓嶅厛蹇収鐜拌缃戝叧浜岃繘鍒跺埌 backup/锛堜繚鐣欐渶杩?5 浠斤級锛岄厤鍚?rollback-release.sh gateway <ver> 鍗曚欢鍥為€€銆?GW=/opt/dsh/workspace/easyssh-gateway
GKIT=""
for d in "$IN"/[Ee]asyssh-gateway-*; do [ -d "$d" ] && GKIT="$d" && break; done
# R-20261203：[Ee] 双写兼容——R-20261128-004 目录品牌化后交付目录为 EasySSH-gateway-<ver>（大写），套件内二进制仍为小写 crate 名
if [ -z "$GKIT" ] && [ -f "$IN/EasySSH-$VER-gateway-deploy.zip" ]; then
  GKIT="$IN/.gw-kit"; rm -rf "$GKIT"; mkdir -p "$GKIT"
  unzip -q -o "$IN/EasySSH-$VER-gateway-deploy.zip" -d "$GKIT"
fi
if [ -n "$GKIT" ]; then
  GBIN=$(ls "$GKIT"/easyssh-gateway* 2>/dev/null | grep -v 'SHA256SUMS' | head -1) || true
  [ -n "$GBIN" ] || { echo "!! 缃戝叧閮ㄧ讲濂椾欢缂?easyssh-gateway 浜岃繘鍒? $GKIT"; exit 1; }
  # SHA256 鏍￠獙锛堝浠惰嚜甯?SHA256SUMS 涓庡疄闄呮枃浠堕€愪欢姣斿锛涘け璐ュ嵆鎷掓敹锛?  if [ -f "$GKIT/SHA256SUMS" ]; then
    (cd "$GKIT" && sha256sum -c SHA256SUMS >/dev/null 2>&1) || { echo "!! 缃戝叧閮ㄧ讲濂椾欢 SHA256 鏍￠獙澶辫触鈥斺€旀嫆缁濊惤浣?; exit 1; }
    echo "    缃戝叧濂椾欢 SHA256 鏍￠獙 鉁?
  else
    echo "鈿?缃戝叧濂椾欢鏃?SHA256SUMS锛岃烦杩囨牎楠岋紙寤鸿寮€鍙戞満鏋勫缓琛ラ綈锛?
  fi
  mkdir -p "$GW/releases"
  GDST="$GW/releases/v$VER"
  mkdir -p "$GDST"
  cp -f "$GBIN" "$GDST/$(basename "$GBIN")"
  chmod +x "$GDST/$(basename "$GBIN")" 2>/dev/null || true
  for f in config.toml.template deploy.sh keys.example.php; do
    [ -f "$GKIT/$f" ] && cp -f "$GKIT/$f" "$GDST/"
  done
  # 蹇収鐜拌缃戝叧浜岃繘鍒讹紙鍗曚欢鍥為€€渚濇嵁锛屼繚鐣欐渶杩?5 浠斤級
  CURBIN=""
  for c in "$GW/current/easyssh-gateway" "$GW/current/easyssh-gateway.exe" "$GW/easyssh-gateway" "$GW/easyssh-gateway.exe"; do
    [ -f "$c" ] && CURBIN="$c" && break
  done
  if [ -n "$CURBIN" ]; then
    CURV=$(grep -oP '^version=\K\S+' "$GW/version" 2>/dev/null || echo unknown)
    BKS="$GW/backup/easyssh-gateway-$CURV-$(date +%Y%m%d-%H%M%S)"
    mkdir -p "$GW/backup"; cp -f "$CURBIN" "$BKS"; chmod +x "$BKS" 2>/dev/null || true
    ls -1dt "$GW"/backup/easyssh-gateway-* 2>/dev/null | tail -n +6 | while read -r old; do rm -rf "$old"; done
    echo "    宸插揩鐓х幇琛岀綉鍏充簩杩涘埗 鈫?$(basename "$BKS")锛坆ackup/ 淇濈暀鏈€杩?5 浠斤級"
  else
    echo "    鏈彂鐜扮幇琛岀綉鍏充簩杩涘埗锛堥娆￠儴缃诧級锛屾棤蹇収"
  fi
  echo "    缃戝叧濂椾欢宸茶惤浣? $GDST锛堟湭閲嶅惎缃戝叧鏈嶅姟鈥斺€旀寜 docs/HANDOFF-server.md 鐢辫繍缁存墽琛屾洿鏂帮級"
else
  echo "    鏈増鏃犵綉鍏抽儴缃插浠讹紝璺宠繃缃戝叧钀戒綅"
fi

echo "==> [2/5] 鍔熻兘鎬昏椤垫鏌?
if [ -f "$IN/features.html" ]; then
  cp -f "$IN/features.html" "$SITE/site/features.html"
  echo "    宸茬敤浜や粯鐨?features.html 鏇存柊鍔熻兘椤?
elif grep -q "$VER" "$SITE/site/features.html"; then
  echo "    鐜版湁 features.html 宸插惈 v$VER 鏍囨敞 鉁?
else
  echo "鈿?features.html 鏈惈 v$VER 鏍囨敞涓斾氦浠樼洰褰曟湭鎻愪緵鏂扮増鈥斺€旇浜哄伐鏇存柊鍚庨噸璺?
  exit 1
fi

# 鑻辨枃鐗堝姛鑳介〉鍙岃鍚屾(2026-11-14 璧?寮烘牎楠?
if [ -f "$IN/en/features.html" ]; then
  mkdir -p "$SITE/site/en"
  cp -f "$IN/en/features.html" "$SITE/site/en/features.html"
  echo "    宸茬敤浜や粯鐨?en/features.html 鏇存柊鑻辨枃鍔熻兘椤?
elif grep -q "$VER" "$SITE/site/en/features.html" 2>/dev/null; then
  echo "    鐜版湁 en/features.html 宸插惈 v$VER 鏍囨敞(鍙岃鍚屾) 鉁?
else
  echo "鈿?en/features.html 鏈惈 v$VER 鏍囨敞涓斾氦浠樼洰褰曟湭鎻愪緵鏂扮増鈥斺€斾腑鑻辨枃鍔熻兘椤靛繀椤诲悓姝ユ洿鏂板悗閲嶈窇"
  exit 1
fi

echo "==> [3/5] 瀹樼綉鍚屾"
cd "$SITE" && node tools/sync.js | tail -3

echo "==> [4/5] 鑷"
node tools/update-selftest.js >/dev/null && echo "    鍔犲瘑鍗忚鑷祴 鉁?
bash tools/healthcheck.sh | tail -1

echo "==> [5/5] 鏍￠獙 latestVersion"
LV=$(python3 -c "import json;print(json.load(open('site/data/site-data.json'))['latestVersion'])")
[ "$LV" = "$VER" ] || { echo "!! site-data latestVersion=$LV != $VER"; exit 1; }
echo "鉁?v$VER 鍙戝竷瀹屾垚: latestVersion=$LV, 鍗囩骇鎺ュ彛宸叉寚鍚戞柊鐗?
[ -n "$SNAP" ] && echo "  鍥炴粴渚濇嵁: bash tools/rollback-release.sh锛堝彂甯冨墠蹇収 $(basename "$SNAP")锛?
echo "  锛坵ebroot 椤甸潰鏂囦欢鐢?root 渚у畾鏃朵换鍔¤嚜鍔ㄤ粠 site/ 鍚屾锛岀害 5 鍒嗛挓鍐呯敓鏁堬級"
