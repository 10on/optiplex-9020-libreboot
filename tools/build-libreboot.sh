#!/bin/bash
# macOS + Docker: готовит образ Libreboot для OptiPlex 9020 SFF и кладёт его в dump-tools/libreboot/.
#   1. скачивает релиз и исходники lbmk, проверяет GPG-подпись и SHA-512
#   2. делает `./mk inject` (ME, MAC) в контейнере Debian
#   3. проверяет результат: не DO_NOT_FLASH, размер, дескриптор, ME не пустой, MAC = заданному
#
# Использование:
#   bash build-libreboot.sh                    # полный путь (нужен запущенный Docker Desktop)
#   bash build-libreboot.sh --post <tar.xz>    # только проверка и раскладка готового tar.xz
# Переменные: MAC=xx:xx:xx:xx:xx:xx (обязательно)  VARIANT=<суффикс имени .rom>  WORK=<рабочий каталог>

set -euo pipefail
TOOLS=$(cd "$(dirname "$0")" && pwd)
REL=26.01rev1
BOARD=dell9020sff_nri_12mb
BASE=https://rsync.libreboot.org/stable/$REL
ROMTAR=libreboot-${REL}_${BOARD}.tar.xz
SRCTAR=libreboot-${REL}_src.tar.xz
MAC=${MAC:?"задайте MAC=xx:xx:xx:xx:xx:xx (MAC сетевой карты этой платы)"}
VARIANT=${VARIANT:-seabios_${BOARD}_libgfxinit_corebootfb.rom}
KEYFPR=8BB1F7D28CF7696DBF4F71925C654067D383B1FF
WORK=${WORK:-$HOME/Downloads/libreboot-build}
die() { echo "ОШИБКА: $*" >&2; exit 1; }

postprocess() {   # $1 — tar.xz после inject
  python3 - "$1" "$VARIANT" "$MAC" "${OUTDIR:-$TOOLS/libreboot}" "$REL" "$BOARD" <<'PY'
import sys, tarfile, os, struct, hashlib, datetime
tarpath, variant, mac, outdir, rel, board = sys.argv[1:7]
SIZE = 12 * 1024 * 1024
def fail(m): print("ОШИБКА:", m); sys.exit(1)
t = tarfile.open(tarpath)
cand = [m.name for m in t.getmembers() if m.isfile() and m.name.endswith(".rom") and m.name.endswith(variant)]
if len(cand) != 1: fail(f"нужен ровно один образ *{variant}, найдено: {cand}")
name = cand[0]
if "DO_NOT_FLASH" in os.path.basename(name): fail(f"образ всё ещё помечен DO_NOT_FLASH — inject не выполнен ({os.path.basename(name)[:40]}…)")
d = t.extractfile(name).read()
if len(d) != SIZE: fail(f"размер образа {len(d)}, ожидалось {SIZE} (лишний байт = inject не выполнен)")
if d[0x10:0x14] != bytes([0x5a, 0xa5, 0xf0, 0x0f]): fail("нет сигнатуры Flash Descriptor на 0x10")
frba = ((struct.unpack_from("<I", d, 0x14)[0] >> 16) & 0xff) << 4
def region(i):
    v = struct.unpack_from("<I", d, frba + 4 * i)[0]; b, l = v & 0x7fff, (v >> 16) & 0x7fff
    return None if b > l else (b << 12, (l << 12) | 0xfff)
def empty(x): return x.count(0xff) == len(x) or x.count(0) == len(x)
me, gbe, bios = region(2), region(3), region(1)
if not me or empty(d[me[0]:me[1] + 1]): fail("ME-регион пуст — inject не выполнен")
if not bios or empty(d[bios[0]:bios[1] + 1]): fail("BIOS-регион пуст")
if not gbe: fail("в образе нет GbE-региона — MAC не задать")
got = ":".join("%02x" % x for x in d[gbe[0]:gbe[0] + 6])
if got != mac.lower(): fail(f"MAC в образе {got}, ожидался {mac}")
if b"LARCHIVE" not in d[bios[0]:bios[1] + 1]: print("ПРЕДУПРЕЖДЕНИЕ: в BIOS-регионе не найден CBFS (LARCHIVE)")
os.makedirs(outdir, exist_ok=True)
open(os.path.join(outdir, "libreboot.rom"), "wb").write(d)
h = hashlib.sha256(d).hexdigest()
open(os.path.join(outdir, "libreboot.rom.sha256"), "w").write(f"{h}  libreboot.rom\n")
open(os.path.join(outdir, "libreboot.info"), "w").write(
    f"Libreboot {rel}, {board}\nОбраз: {os.path.basename(name)}\nMAC: {got}\nSHA-256: {h[:32]}…\nСобран: {datetime.date.today()}\n")
print(f"OK: {os.path.basename(name)}\n    MAC {got}, ME {me[1]-me[0]+1} байт, SHA-256 {h[:16]}…\n    -> {outdir}/libreboot.rom")
PY
}

if [ "${1:-}" = "--post" ]; then [ -f "${2:-}" ] || die "нужен путь к tar.xz"; postprocess "$2"; exit; fi

mkdir -p "$WORK/out"; cd "$WORK"
echo "==> Скачиваю релиз $REL (образ 4 МБ + исходники ~480 МБ)"
for f in "roms/$ROMTAR" "roms/$ROMTAR.sha512" "roms/$ROMTAR.sig" "$SRCTAR" "$SRCTAR.sha512" "$SRCTAR.sig"; do
  [ -s "$(basename "$f")" ] || curl -fL -C - -o "$(basename "$f")" "$BASE/$f"
done
[ -s lbkey.asc ] || curl -fsSL -o lbkey.asc https://libreboot.org/lbkey.asc

echo "==> Проверяю подписи и хэши"
export GNUPGHOME=$WORK/gnupg; mkdir -p "$GNUPGHOME"; chmod 700 "$GNUPGHOME"
gpg --batch --quiet --import lbkey.asc 2>/dev/null
for f in "$ROMTAR" "$SRCTAR"; do
  gpg --batch --status-fd 1 --verify "$f.sig" "$f" 2>/dev/null | grep -q "VALIDSIG $KEYFPR" || die "подпись $f недействительна"
  shasum -a 512 -c "$f.sha512" >/dev/null || die "SHA-512 $f не совпал"
  echo "    OK: $f"
done
[ -d src ] || { mkdir src; tar -xJf "$SRCTAR" -C src --strip-components=1; }

docker info >/dev/null 2>&1 || { echo "==> Запускаю Docker Desktop"; open -a Docker; for _ in $(seq 1 40); do docker info >/dev/null 2>&1 && break; sleep 3; done; }
docker info >/dev/null 2>&1 || die "Docker не запущен"

cat > inject-in-container.sh <<'INNER'
set -eu
export DEBIAN_FRONTEND=noninteractive
echo "### apt update"; apt-get update -qq
pkgs=$(sh -c '. /in/src/config/dependencies/debian; printf "%s" "$pkglist"')
# на arm64 часть пакетов (например libx86) не существует — они нужны только для сборки coreboot, не для inject
avail=""
for p in $pkgs; do
  if apt-cache show "$p" >/dev/null 2>&1; then avail="$avail $p"; else echo "### пропускаю недоступный пакет: $p"; fi
done
echo "### apt install (долго)"
apt-get install -y -qq --no-install-recommends $avail > /tmp/apt.log 2>&1 || { echo "APT FAILED:"; tail -25 /tmp/apt.log; exit 1; }
useradd -m lb
cp -r /in/src /home/lb/lbmk
cp "/in/$ROMTAR" "/home/lb/$ROMTAR"    # имя файла = имя платы для lbmk, переименовывать нельзя
chown -R lb:lb /home/lb
echo "### ./mk inject (setmac $MAC)"
su lb -c "cd ~/lbmk && git config --global user.name lb && git config --global user.email lb@localhost && ./mk inject ~/$ROMTAR setmac $MAC"
cp "/home/lb/$ROMTAR" /out/injected.tar.xz
echo "### DONE"
INNER
rm -f out/injected.tar.xz
echo "==> inject в контейнере Debian (10-20 минут, нужен интернет: Lenovo-пакет с ME)"
docker run --rm -e ROMTAR="$ROMTAR" -e MAC="$MAC" -v "$WORK":/in:ro -v "$WORK/out":/out debian:bookworm bash /in/inject-in-container.sh
[ -s out/injected.tar.xz ] || die "inject не дал результата"

echo "==> Проверяю результат"
postprocess out/injected.tar.xz
echo
echo "ГОТОВО. Теперь обновите флешку:  bash $TOOLS/make-stick.sh --update"
