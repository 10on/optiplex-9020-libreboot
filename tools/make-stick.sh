#!/bin/bash
# macOS: собирает загрузочную флешку для снятия дампа BIOS.
#   раздел 1: ARCH_YYYYMM — Arch Linux live (UEFI). В меню загрузки вписаны iomem=relaxed
#             и script=…autorun.sh, так что меню дампа открывается само.
#   раздел 2: DUMP        — bios-dump.sh, HOWTO.txt и место под дампы
#
# Использование:
#   sudo bash make-stick.sh /dev/diskN [путь/к/archlinux.iso]   # собрать флешку (СТИРАЕТ диск)
#   bash make-stick.sh --update                                  # обновить скрипты на уже собранной флешке
#   bash make-stick.sh --stage-only <каталог> [iso]              # проверка раскладки без диска

set -euo pipefail
TOOLS=$(cd "$(dirname "$0")" && pwd)
DEFAULT_ISO="$HOME/Downloads/archlinux-2026.09.01-x86_64.iso"
[ -n "${SUDO_USER:-}" ] && DEFAULT_ISO="$(eval echo ~"$SUDO_USER")/Downloads/archlinux-2026.09.01-x86_64.iso"
# copytoram=n обязателен: иначе Arch копирует образ в RAM и размонтирует /run/archiso/bootmnt,
# а script= читает autorun.sh именно оттуда.
AUTORUN_OPTS="iomem=relaxed copytoram=n script=/run/archiso/bootmnt/autorun.sh"

die() { echo "ОШИБКА: $*" >&2; exit 1; }

# Правит загрузчик и кладёт скрипты. Идемпотентно: можно запускать повторно.
apply_tools() {   # $1 — раздел ARCH, $2 — раздел DUMP
  local arch=$1 dump=$2 e1 e2 plain
  e1=$arch/loader/entries/01-archiso-linux.conf
  e2=$arch/loader/entries/02-archiso-speech-linux.conf
  plain=$arch/loader/entries/05-shell-only.conf
  [ -f "$e1" ] || die "нет $e1 — это не флешка, собранная этим скриптом"

  echo "==> Загрузчик: автозапуск меню в пункте 01, iomem=relaxed везде"
  # 02 (speech): только iomem=relaxed; 01: iomem=relaxed + автозапуск
  grep -q 'iomem=relaxed' "$e2" || sed -i.bak '/^options/ s/$/ iomem=relaxed/' "$e2"
  local opt
  for opt in $AUTORUN_OPTS; do
    grep -qF "$opt" "$e1" || sed -i.bak '/^options/ s#$# '"$opt"'#' "$e1"
  done
  sed -i.bak 's/^title .*/title    Arch Linux (UEFI) - меню дампа BIOS запустится само/' "$e1"
  # 05: запасной вход — просто консоль Arch без автозапуска
  cat > "$plain" <<ENTRY
title    Arch Linux (UEFI) - только консоль, без автозапуска
sort-key 05
linux    /arch/boot/x86_64/vmlinuz-linux
initrd   /arch/boot/x86_64/initramfs-linux.img
options  archisobasedir=arch archisosearchuuid=$(basename "$arch"/boot/*.uuid .uuid) iomem=relaxed
ENTRY
  rm -f "$e1.bak" "$e2.bak"

  # Без паузы: сразу грузится пункт 01. Меню открывается, если держать Пробел при старте загрузчика.
  local lc=$arch/loader/loader.conf
  if grep -q '^timeout' "$lc"; then sed -i.bak 's/^timeout.*/timeout 0/' "$lc"; rm -f "$lc.bak"
  else echo 'timeout 0' >> "$lc"; fi

  echo "==> Скрипты"
  cp "$TOOLS/autorun.sh" "$arch/autorun.sh"
  cp "$TOOLS/bios-dump.sh" "$TOOLS/HOWTO.txt" "$dump"/
  mkdir -p "$dump/dumps"
# (устарело: старая UEFI-флешка, см. grub-стик через build-flasher-iso.sh)
}

stage_files() {   # $1 — куда класть Arch, $2 — куда класть скрипты; $WORK — распакованный ISO
  echo "==> Копирую Arch live ($(du -sh "$WORK" | cut -f1))"
  mkdir -p "$1" "$2"
  cp -R "$WORK"/. "$1"/
  apply_tools "$1" "$2"
}

extract_iso() {
  [ -f "$ISO" ] || die "нет ISO: $ISO"
  LABEL=$(file -b "$ISO" | sed -n "s/.*'\(.*\)'.*/\1/p")
  [ -n "$LABEL" ] && [ "${#LABEL}" -le 11 ] || die "не удалось определить метку ISO (получено: '$LABEL')"
  WORK=$(mktemp -d "${TMPDIR:-/tmp}/archiso.XXXXXX")
  trap 'chmod -R u+w "$WORK" 2>/dev/null; rm -rf "$WORK"' EXIT
  echo "==> Распаковываю ISO (метка $LABEL)"
  bsdtar -xf "$ISO" -C "$WORK"
  chmod -R u+w "$WORK"
  [ -f "$WORK"/loader/entries/01-archiso-linux.conf ] || die "в ISO нет loader/entries — не тот образ?"
}

# ---------------------------------------------------------------- режимы без диска
if [ "${1:-}" = "--stage-only" ]; then
  OUT=${2:?нужен каталог}; ISO=${3:-$DEFAULT_ISO}
  extract_iso
  stage_files "$OUT/ARCH" "$OUT/DUMP"
  echo "==> Готово (тестовая раскладка): $OUT"
  exit 0
fi

if [ "${1:-}" = "--update" ]; then
  # Каталоги можно передать явно (для теста): --update <ARCH> <DUMP>
  A=${2:-}; D=${3:-}
  if [ -z "$A" ]; then
    A=$(ls -d /Volumes/ARCH_* 2>/dev/null | head -1 || true)
    D=/Volumes/DUMP
  fi
  [ -d "$A" ] && [ -d "$D" ] || die "не нашёл смонтированные разделы ARCH_* и DUMP — воткните флешку в мак"
  echo "Обновляю: $A и $D (диск не форматируется)"
  apply_tools "$A" "$D"
  find "$A" "$D" -name '._*' -delete 2>/dev/null || true
  sync
  echo "ГОТОВО. Флешку можно извлечь (перетащить в корзину / diskutil eject)."
  exit 0
fi

# ---------------------------------------------------------------- боевой режим
DISK=${1:-}; ISO=${2:-$DEFAULT_ISO}
[[ "$DISK" =~ ^/dev/disk[0-9]+$ ]] || die "использование: sudo bash $0 /dev/diskN [iso]"
[ "$(id -u)" = 0 ] || exec sudo bash "$0" "$@"

INFO=$(diskutil info "$DISK") || die "нет такого диска"
echo "$INFO" | grep -q 'Device Location:.*External' || die "$DISK не внешний диск — отказ"
echo "$INFO" | grep -q 'Protocol:.*USB'             || die "$DISK не на USB — отказ"
BYTES=$(echo "$INFO" | sed -n 's/.*Disk Size:.*(\([0-9]*\) Bytes).*/\1/p' | head -1)
[ -n "$BYTES" ] && [ "$BYTES" -le 137438953472 ] || die "диск больше 128 ГБ или размер не определён — отказ"
[ "$BYTES" -ge 3500000000 ] || die "флешка меньше 3.5 ГБ — не хватит места"

echo
diskutil list "$DISK"
echo
echo "$INFO" | grep -E 'Device / Media Name|Disk Size|Protocol'
echo
echo "ВСЁ на $DISK будет СТЁРТО. Для подтверждения введите имя диска (${DISK#/dev/}):"
read -r ANS
[ "$ANS" = "${DISK#/dev/}" ] || die "не совпало — отмена"

extract_iso
echo "==> Размечаю $DISK: MBR, ${LABEL} (1800 МБ, FAT32) + DUMP (остаток, FAT32)"
diskutil unmountDisk "$DISK" >/dev/null || true
diskutil partitionDisk "$DISK" MBR FAT32 "$LABEL" 1800m FAT32 DUMP R

ARCH_MP="/Volumes/$LABEL"; DUMP_MP="/Volumes/DUMP"
[ -d "$ARCH_MP" ] && [ -d "$DUMP_MP" ] || die "разделы не смонтировались ($ARCH_MP, $DUMP_MP)"

stage_files "$ARCH_MP" "$DUMP_MP"
touch "$ARCH_MP/.metadata_never_index" "$DUMP_MP/.metadata_never_index"
find "$ARCH_MP" "$DUMP_MP" -name '._*' -delete 2>/dev/null || true

echo "==> Проверяю копию"
cmp "$WORK/arch/x86_64/airootfs.sfs" "$ARCH_MP/arch/x86_64/airootfs.sfs" || die "airootfs.sfs скопирован с ошибкой"
cmp "$WORK/EFI/BOOT/BOOTx64.EFI"     "$ARCH_MP/EFI/BOOT/BOOTx64.EFI"     || die "BOOTx64.EFI скопирован с ошибкой"
grep -q 'copytoram=n' "$ARCH_MP/loader/entries/01-archiso-linux.conf" && grep -q 'script=/run/archiso/bootmnt/autorun.sh' "$ARCH_MP/loader/entries/01-archiso-linux.conf" || die "автозапуск не вписан"
[ -f "$ARCH_MP/autorun.sh" ] && [ -f "$DUMP_MP/bios-dump.sh" ]                                   || die "скрипты не скопированы"

sync
diskutil eject "$DISK"
echo
echo "ГОТОВО. Флешку можно вынимать. При загрузке меню дампа откроется само."
