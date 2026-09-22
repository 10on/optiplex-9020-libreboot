#!/bin/bash
# Собирает ОДНУ загрузочную флешку: Arch live (BIOS, через GRUB i386-pc, не ISO-хак) +
# bios-dump.sh + HOWTO.txt + образы Libreboot — всё зашито прямо внутрь ISO.
# Второй флешки не требуется: дампы при запуске пишутся в tmpfs (/root/dumps),
# наружу — пункт 6 меню (USB или scp).
#
# Требует: i686-elf-grub (brew install i686-elf-grub), xorriso.
# Использование:
#   bash build-flasher-iso.sh                # собрать ISO в ~/Downloads/arch-bios-flasher-2026.09.01.iso
#   bash build-flasher-iso.sh --write /dev/diskN   # собрать и сразу записать на флешку (СТИРАЕТ диск)

set -euo pipefail
TOOLS=$(cd "$(dirname "$0")" && pwd)
ARCHISO=${ARCHISO:-$HOME/Downloads/archlinux-2026.09.01-x86_64.iso}
OUT=${OUT:-$HOME/Downloads/arch-bios-flasher-2026.09.01.iso}
GRUB=$(brew --prefix i686-elf-grub 2>/dev/null || echo /opt/homebrew/Cellar/i686-elf-grub/2.12)
VOLID=ARCH_202609
die() { echo "ОШИБКА: $*" >&2; exit 1; }

[ -x "$GRUB/bin/i686-elf-grub-mkrescue" ] || die "не найден i686-elf-grub-mkrescue — brew install i686-elf-grub"
export PATH="$GRUB/bin:$PATH"
[ -f "$ARCHISO" ] || die "нет $ARCHISO"

WORK=$(mktemp -d "${TMPDIR:-/tmp}/flasheriso.XXXXXX")
trap 'chmod -R u+w "$WORK" 2>/dev/null; rm -rf "$WORK"' EXIT

echo "==> Распаковываю Arch ISO"
bsdtar -xf "$ARCHISO" -C "$WORK"
chmod -R u+w "$WORK"

echo "==> Кладу инструменты внутрь образа (read-only, но нам нужно только читать)"
mkdir -p "$WORK/tools"
cp "$TOOLS/bios-dump.sh" "$TOOLS/HOWTO.txt" "$WORK/tools/"
for lb in "$TOOLS"/libreboot*/; do
  [ -f "${lb}libreboot.rom" ] || continue
  cp -R "$lb" "$WORK/tools/$(basename "$lb")"
  echo "    $(basename "$lb")"
done
cp "$TOOLS/autorun.sh" "$WORK/autorun.sh"

echo "==> Пишу GRUB grub.cfg (BIOS, поиск по метке $VOLID, без UUID)"
mkdir -p "$WORK/boot/grub"
cat > "$WORK/boot/grub/grub.cfg" <<GRUBCFG
set default=0
set timeout=3

menuentry "Arch Linux (BIOS) - menu dampa/proshivki zapustitsya samo" {
    linux /arch/boot/x86_64/vmlinuz-linux archisobasedir=arch archisolabel=$VOLID iomem=relaxed script=/run/archiso/bootmnt/autorun.sh
    initrd /arch/boot/x86_64/initramfs-linux.img
}

menuentry "Arch Linux (BIOS) - console only, no autorun" {
    linux /arch/boot/x86_64/vmlinuz-linux archisobasedir=arch archisolabel=$VOLID iomem=relaxed
    initrd /arch/boot/x86_64/initramfs-linux.img
}
GRUBCFG

echo "==> Собираю гибридный ISO (grub-mkrescue: свой MBR-загрузчик, без xorriso-патчинга готового образа)"
rm -f "$OUT"
i686-elf-grub-mkrescue -o "$OUT" "$WORK" -- -volid "$VOLID"

echo
echo "ГОТОВО: $OUT ($(du -h "$OUT" | cut -f1))"

if [ "${1:-}" = "--write" ]; then
  DISK=${2:?использование: --write /dev/diskN}
  [[ "$DISK" =~ ^/dev/disk[0-9]+$ ]] || die "нужен /dev/diskN"
  [ "$(id -u)" = 0 ] && die "не запускайте через sudo — попросит пароль сам"
  INFO=$(diskutil info "$DISK") || die "нет такого диска"
  echo "$INFO" | grep -q "Device Location:.*External" || die "$DISK не внешний — отказ"
  echo "$INFO" | grep -q "Protocol:.*USB"             || die "$DISK не USB — отказ"
  echo; diskutil list "$DISK"; echo
  echo "ВСЁ на $DISK будет СТЁРТО. Введите имя диска для подтверждения (${DISK#/dev/}):"
  read -r a; [ "$a" = "${DISK#/dev/}" ] || die "не совпало — отмена"
  diskutil unmountDisk "$DISK"
  sudo dd if="$OUT" of="/dev/r${DISK#/dev/}" bs=4m
  diskutil eject "$DISK"
  echo "Записано на $DISK."
fi
