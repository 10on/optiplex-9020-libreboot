#!/usr/bin/env bash
# Запускается Arch live при загрузке (параметр ядра script=/run/archiso/bootmnt/autorun.sh).
# Всё нужное (bios-dump.sh, образы Libreboot) зашито прямо в этот ISO — второй флешки не требуется.
# Дампы пишутся в tmpfs (/root/dumps), копия наружу — пункт 6 меню (USB или scp).

if [ "${TERM:-}" = linux ]; then
  setfont ter-v16n 2>/dev/null || setfont cyr-sun16 2>/dev/null
fi

TOOLS=/run/archiso/bootmnt/tools
if [ ! -f "$TOOLS/bios-dump.sh" ]; then
  echo "Не найден $TOOLS/bios-dump.sh — образ собран неправильно."
  exit 1
fi

# отдельная интерактивная консоль по COM (та же линия, что и лог coreboot) —
# можно работать с машиной удалённо, не трогая физический экран/клавиатуру
agetty --autologin root -8 115200 ttyS0 linux &

bash "$TOOLS/bios-dump.sh"

echo
echo "Меню закрыто. Запустить снова:  bash $TOOLS/bios-dump.sh"
