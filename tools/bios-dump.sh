#!/usr/bin/env bash
# Dell OptiPlex 9020 SFF — меню для снятия дампа стокового BIOS (джампер SERVICE_MODE).
# Чтение (пункты 1-6) ничего не пишет в SPI-флеш. Пункт 7 — запись Libreboot, с проверками и подтверждениями.
#
# Запуск в Arch live:   mount -L DUMP /mnt && bash /mnt/bios-dump.sh
# Для отладки: FLASHPROG=<путь к flashprog>, DUMP_ROOT=<каталог для дампов>

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# SCRIPT_DIR может лежать на read-only ISO9660 (зашит прямо в загрузочный образ) —
# дампы туда не пишем, кладём в tmpfs-overlay корня live-системы.
DUMP_ROOT=${DUMP_ROOT:-/root/dumps}
FLASHPROG=${FLASHPROG:-flashprog}
EXPECTED_SIZE=12582912
FORCED="internal:laptop=force_I_want_a_brick,boardmismatch=force"
PROG="internal"
CHIP=""
PROBED=0
LAST_DIR=""
REGN=(Descriptor BIOS ME GbE PDR)

if [ -t 1 ]; then
  R=$'\e[31m'; G=$'\e[32m'; Y=$'\e[33m'; B=$'\e[1m'; N=$'\e[0m'
else
  R=; G=; Y=; B=; N=
fi
ok()   { printf '  %s[ OK ]%s %s\n' "$G" "$N" "$*"; }
bad()  { printf '  %s[FAIL]%s %s\n' "$R" "$N" "$*"; }
warn() { printf '  %s[ !! ]%s %s\n' "$Y" "$N" "$*"; }
title(){ printf '\n%s== %s ==%s\n' "$B" "$*" "$N"; }

confirm() {
  local a
  printf '%s%s%s [y/N]: ' "$B" "$1" "$N"
  read -r a || return 1
  case "$a" in y|Y|yes|д|Д|да|Да) return 0 ;; *) return 1 ;; esac
}
pause() { printf '\nEnter — назад в меню… '; read -r _ || true; }

sha()   { if command -v sha256sum >/dev/null 2>&1; then sha256sum "$@"; else shasum -a 256 "$@"; fi; }
fsize() { wc -c <"$1" | tr -d ' '; }
le32()  { od -An -tu4 -j "$2" -N4 "$1" | tr -d ' '; }          # 32-бит слово: файл, смещение
dmi()   { dmidecode -s "$1" 2>/dev/null | head -1; }

need_flashprog() {
  command -v "$FLASHPROG" >/dev/null 2>&1 && return 0
  bad "flashprog не найден — сначала пункт 2"
  return 1
}

fp_run() {
  local cmd=("$FLASHPROG" -p "$PROG")
  [ -n "$CHIP" ] && cmd+=(-c "$CHIP")
  cmd+=("$@")
  printf '  $ %s\n' "${cmd[*]}"
  "${cmd[@]}"
}

# ---------------------------------------------------------------- 1. окружение
do_check() {
  title "Окружение"
  if [ "$(id -u)" = 0 ]; then ok "root"; else bad "нужен root (sudo -i)"; fi

  if grep -qw 'iomem=relaxed' /proc/cmdline 2>/dev/null; then
    ok "iomem=relaxed в cmdline"
  else
    bad "нет iomem=relaxed — без него flashprog упадёт на /dev/mem (перезагрузка: в меню загрузки нажать e, дописать в options)"
  fi

  if [ -d /sys/firmware/efi ]; then
    local sb
    sb=$(od -An -tu1 -j4 -N1 /sys/firmware/efi/efivars/SecureBoot-8be4df61-93ca-11d2-aa0d-00e098032b8c 2>/dev/null | tr -d ' ')
    case "$sb" in
      1) bad "Secure Boot ВКЛЮЧЁН — выключите в BIOS" ;;
      0) ok "Secure Boot выключен" ;;
      *) warn "Secure Boot: состояние не определено" ;;
    esac
  else
    warn "загрузка не в UEFI-режиме"
  fi

  if command -v "$FLASHPROG" >/dev/null 2>&1; then
    ok "flashprog: $("$FLASHPROG" --version 2>&1 | head -1)"
  else
    bad "flashprog не установлен (пункт 2)"
  fi

  if lsmod 2>/dev/null | grep -q '^spi_intel'; then
    warn "загружен spi_intel* — нужно выгрузить (пункт 2)"
  else
    ok "модуль spi-intel-platform не загружен"
  fi

  if ping -c1 -W2 archlinux.org >/dev/null 2>&1; then
    ok "сеть есть"
  else
    warn "сети нет (нужна только для установки flashprog и копирования по scp)"
  fi

  if mkdir -p "$DUMP_ROOT" 2>/dev/null && [ -w "$DUMP_ROOT" ]; then
    ok "каталог дампов: $DUMP_ROOT ($(df -h "$DUMP_ROOT" | awk 'NR==2{print $4}') свободно)"
  else
    bad "каталог дампов недоступен для записи: $DUMP_ROOT"
  fi

  local model tag
  model=$(dmi system-product-name); tag=$(dmi system-serial-number)
  echo "  Модель: ${model:-?} | Service Tag: ${tag:-?} | BIOS: $(dmi bios-version) $(dmi bios-release-date)"
  case "$model" in *9020*) ;; *) warn "это не OptiPlex 9020 (dmidecode: '${model:-?}') — уверены, что та машина?" ;; esac
}

# ---------------------------------------------------------------- 2. подготовка
do_setup() {
  title "Подготовка"
  if lsmod 2>/dev/null | grep -q '^spi_intel'; then
    if confirm "Выгрузить модуль spi-intel-platform (rmmod)?"; then
      rmmod spi-intel-platform 2>&1 && ok "rmmod выполнен" || bad "rmmod не удался"
    fi
  else
    ok "spi-intel-platform уже выгружен"
  fi

  if command -v "$FLASHPROG" >/dev/null 2>&1; then
    ok "flashprog уже установлен"
  elif confirm "Установить flashprog (pacman -Sy flashprog, нужна сеть)?"; then
    echo "  Жду окончания инициализации системы (ключи pacman), до 90 сек…"
    timeout 90 systemctl is-system-running --wait >/dev/null 2>&1
    pacman -Sy --noconfirm flashprog && ok "flashprog установлен" || bad "установка не удалась (сеть? зеркала?)"
  fi
}

# ---------------------------------------------------------------- 3. проба чипа
do_probe() {
  title "Поиск SPI-чипа (только определение, дамп не снимается)"
  need_flashprog || return 1
  PROBED=0
  local out rc
  while :; do
    out=$(fp_run 2>&1); rc=$?
    printf '%s\n' "$out" | sed 's/^/    /'
    if printf '%s' "$out" | grep -qi 'specify which chip'; then
      local c
      printf 'Несколько подходящих чипов. Введите имя чипа для -c (пусто — отмена): '
      read -r c || return 1
      [ -z "$c" ] && return 1
      CHIP=$c
      continue
    fi
    break
  done

  if printf '%s' "$out" | grep -qiE 'locked|protected|not accessible|access denied'; then
    warn "похоже, часть регионов заблокирована — проверьте джампер SERVICE_MODE (полное обесточивание перед установкой!)"
  fi

  if [ "$rc" -eq 0 ]; then
    PROBED=1
    ok "чип определён (программатор: -p $PROG${CHIP:+ -c $CHIP})"
    return 0
  fi

  bad "flashprog завершился с ошибкой ($rc)"
  if [ "$PROG" = "internal" ]; then
    warn "Форсированный режим ($FORCED) обходит проверки платы и типа машины."
    warn "Используйте только если сообщение выше прямо требует эти флаги."
    if confirm "Повторить с форсированными флагами?"; then
      PROG=$FORCED
      do_probe
      return $?
    fi
  fi
  return 1
}

# ---------------------------------------------------------------- проверка дампов
show_regions() {                       # $1 — файл; возвращает 1, если ME/BIOS пустые
  local f=$1 flmap0 frba i v b l base limit sz nff nz st rc=0
  flmap0=$(le32 "$f" 20)
  frba=$(( ((flmap0 >> 16) & 255) << 4 ))
  echo "  Регионы (FRBA=0x$(printf '%x' "$frba")):"
  for i in 0 1 2 3 4; do
    v=$(le32 "$f" $((frba + 4 * i)))
    b=$(( v & 32767 )); l=$(( (v >> 16) & 32767 ))
    if [ "$b" -gt "$l" ]; then
      printf '    %-11s не используется\n' "${REGN[$i]}"
      continue
    fi
    base=$(( b << 12 )); limit=$(( (l << 12) | 4095 )); sz=$(( limit - base + 1 ))
    if [ "$limit" -ge "$(fsize "$f")" ]; then
      printf '    %-11s 0x%06x..0x%06x  ВЫХОДИТ ЗА РАЗМЕР ФАЙЛА\n' "${REGN[$i]}" "$base" "$limit"
      rc=1; continue
    fi
    nff=$(tail -c +$((base + 1)) "$f" | head -c "$sz" | LC_ALL=C tr -d '\377' | wc -c | tr -d ' ')
    nz=$( tail -c +$((base + 1)) "$f" | head -c "$sz" | LC_ALL=C tr -d '\000' | wc -c | tr -d ' ')
    if   [ "$nff" -eq 0 ]; then st="ПУСТО (все FF)"
    elif [ "$nz"  -eq 0 ]; then st="ПУСТО (все 00)"
    else st="данные есть"; fi
    printf '    %-11s 0x%06x..0x%06x  %8d байт  %s\n' "${REGN[$i]}" "$base" "$limit" "$sz" "$st"
    case "$i:$st" in [12]:ПУСТО*) rc=1 ;; esac
  done
  return $rc
}

verify_dir() {                         # $1 — каталог с dump*.bin
  local d=$1 f sz h first_h="" n=0 rc=0
  set -- "$d"/dump*.bin
  if [ ! -e "$1" ]; then bad "в $d нет dump*.bin"; return 1; fi
  echo "  Каталог: $d"
  for f in "$@"; do
    n=$((n + 1))
    sz=$(fsize "$f"); h=$(sha "$f" | awk '{print $1}')
    if [ "$sz" = "$EXPECTED_SIZE" ]; then ok "$(basename "$f"): $sz байт, ${h:0:16}…"
    else bad "$(basename "$f"): размер $sz, ожидалось $EXPECTED_SIZE"; rc=1; fi
    if [ -z "$first_h" ]; then first_h=$h
    elif [ "$h" != "$first_h" ]; then bad "хэш $(basename "$f") НЕ совпадает с первым дампом — чтение нестабильное"; rc=1; fi
  done
  [ "$n" -ge 3 ] || { warn "дампов меньше трёх ($n)"; }
  [ "$rc" -eq 0 ] && ok "все $n хэша совпадают"

  f=$1
  if [ "$(od -An -tx1 -j16 -N4 "$f" | tr -d ' \n')" = "5aa5f00f" ]; then
    ok "сигнатура Flash Descriptor 5A A5 F0 0F на смещении 0x10"
    show_regions "$f" || { bad "ME или BIOS-регион пуст"; rc=1; }
  else
    bad "нет сигнатуры Flash Descriptor на 0x10 — дамп мусорный"; rc=1
  fi
  return $rc
}

# ---------------------------------------------------------------- 4. снять дамп
write_info() {                         # $1 — каталог сессии
  local d=$1
  {
    echo "Дата:         $(date '+%Y-%m-%d %H:%M:%S')"
    echo "Модель:       $(dmi system-product-name)"
    echo "Service Tag:  $(dmi system-serial-number)"
    echo "BIOS:         $(dmi bios-version) от $(dmi bios-release-date)"
    echo "flashprog:    $("$FLASHPROG" --version 2>&1 | head -1)"
    echo "Параметры:    -p $PROG${CHIP:+ -c $CHIP}"
    echo "Ядро:         $(uname -r); cmdline: $(cat /proc/cmdline 2>/dev/null)"
    echo
    echo "SHA256:"
    (cd "$d" && sha dump*.bin)
  } > "$d/info.txt"
}

do_dump() {
  title "Снятие дампа: 3 чтения + проверка"
  need_flashprog || return 1
  if [ "$PROBED" != 1 ]; then
    warn "чип ещё не определяли — сначала проба"
    do_probe || return 1
  fi

  local tag dir i f
  tag=$(dmi system-serial-number); [ -z "$tag" ] && tag=unknown
  dir="$DUMP_ROOT/9020-$tag-$(date +%Y%m%d-%H%M)"
  echo "  Будет создан: $dir"
  echo "  Три чтения подряд (dump1.bin, dump2.bin, dump3.bin), каждое до пары минут."
  confirm "Снять дамп?" || return 1
  mkdir -p "$dir" || { bad "не могу создать каталог"; return 1; }

  for i in 1 2 3; do
    f="$dir/dump$i.bin"
    echo; echo "  --- чтение $i из 3 ---"
    fp_run -r "$f" 2>&1 | tee "$dir/dump$i.log"
    if [ "${PIPESTATUS[0]}" -ne 0 ] || [ ! -s "$f" ]; then
      bad "чтение $i не удалось — остановка. Логи: $dir"
      return 1
    fi
  done
  sync

  echo; title "Проверка"
  local rc=0
  verify_dir "$dir" || rc=1
  (cd "$dir" && sha dump*.bin > SHA256SUMS)
  write_info "$dir"
  sync
  LAST_DIR=$dir

  echo
  if [ "$rc" -eq 0 ]; then
    printf '%s  ДАМП В ПОРЯДКЕ.%s Файлы: %s\n' "$G$B" "$N" "$dir"
    echo "  Дальше: пункт 6 — копия на NAS и на вторую флешку (дамп — единственный путь назад)."
  else
    printf '%s  ДАМП НЕ ПРОШЁЛ ПРОВЕРКУ — дальше идти нельзя.%s Логи: %s\n' "$R$B" "$N" "$dir"
  fi
  return $rc
}

# ---------------------------------------------------------------- выбор каталога дампа
pick_dir() {                           # результат в PICKED
  PICKED=""
  local dirs=() d i=1 c
  for d in "$DUMP_ROOT"/*/; do [ -d "$d" ] && dirs+=("${d%/}"); done
  if [ "${#dirs[@]}" -eq 0 ]; then warn "в $DUMP_ROOT дампов нет"; return 1; fi
  for d in "${dirs[@]}"; do
    printf '  %d) %s%s\n' "$i" "$(basename "$d")" "$([ "$d" = "$LAST_DIR" ] && echo '   <- последний')"
    i=$((i + 1))
  done
  printf 'Номер (Enter — последний в списке, 0 — отмена): '
  read -r c || return 1
  [ "$c" = 0 ] && return 1
  [ -z "$c" ] && c=${#dirs[@]}
  case "$c" in *[!0-9]*) bad "нужен номер"; return 1 ;; esac
  [ "$c" -ge 1 ] && [ "$c" -le "${#dirs[@]}" ] || { bad "нет такого номера"; return 1; }
  PICKED=${dirs[$((c - 1))]}
}

do_verify_saved() {
  title "Проверка сохранённых дампов"
  pick_dir || return 1
  verify_dir "$PICKED"
}

# ---------------------------------------------------------------- 6. копирование
do_copy() {
  title "Копирование дампа"
  pick_dir || return 1
  local src=$PICKED c
  echo "  1) на другую USB-флешку / раздел"
  echo "  2) по сети (scp) — например на NAS"
  echo "  0) назад"
  printf 'Выбор: '; read -r c || return 1
  case "$c" in
    1)
      lsblk -pno NAME,SIZE,FSTYPE,LABEL,MOUNTPOINT 2>/dev/null | sed 's/^/    /'
      printf 'Раздел (например /dev/sdb1, пусто — отмена): '
      local dev; read -r dev || return 1
      [ -z "$dev" ] && return 1
      [ -b "$dev" ] || { bad "$dev — не блочное устройство"; return 1; }
      confirm "Скопировать $(basename "$src") на $dev (файлы добавятся, ничего не форматируется)?" || return 1
      mkdir -p /mnt/copy && mount "$dev" /mnt/copy || { bad "не смонтировалось"; return 1; }
      cp -r "$src" /mnt/copy/ && sync
      local f rc=0
      for f in "$src"/*; do
        cmp -s "$f" "/mnt/copy/$(basename "$src")/$(basename "$f")" || { bad "не совпадает: $(basename "$f")"; rc=1; }
      done
      umount /mnt/copy
      [ "$rc" -eq 0 ] && ok "скопировано и сверено побайтно" ;;
    2)
      printf 'Куда (user@host:/путь/): '
      local dst; read -r dst || return 1
      [ -z "$dst" ] && return 1
      confirm "scp -r $(basename "$src") -> $dst ?" || return 1
      scp -r "$src" "$dst" && ok "скопировано" || bad "scp завершился с ошибкой" ;;
  esac
}

# ---------------------------------------------------------------- 7. запись Libreboot
LB_DIR=$SCRIPT_DIR/libreboot
WRITTEN=0

frba_of()    { local fl; fl=$(le32 "$1" 20); echo $(( ((fl >> 16) & 255) << 4 )); }
region_reg() { le32 "$1" $(( $(frba_of "$1") + 4 * $2 )); }       # сырое значение FLREGn
region_sig() { local i s=""; for i in 0 1 2 3 4; do s="$s $(region_reg "$1" "$i")"; done; echo "$s"; }
gbe_mac() {                                                        # первые 6 байт GbE-региона = MAC
  local v b; v=$(region_reg "$1" 3)
  if [ $(( v & 32767 )) -gt $(( (v >> 16) & 32767 )) ]; then echo "нет GbE"; return; fi
  b=$(( (v & 32767) << 12 ))
  od -An -tx1 -j "$b" -N6 "$1" | tr -s ' ' | sed 's/^ //; s/ *$//; s/ /:/g'
}

nic_mac() {                            # MAC первой физической сетевой карты (NIC_MAC — для отладки)
  [ -n "${NIC_MAC:-}" ] && { echo "$NIC_MAC"; return; }
  local i
  for i in /sys/class/net/*; do
    [ -e "$i/device" ] || continue
    cat "$i/address" 2>/dev/null && return
  done
}

find_stock_dump() {                    # $1 — Service Tag из dmidecode, $2 — MAC сетевой карты
  STOCK_DIR=""
  local tag=$1 nic=$2 d t
  for d in "$DUMP_ROOT"/*/; do
    d=${d%/}
    [ -f "$d/info.txt" ] || continue
    t=$(sed -n 's/^Service Tag:  //p' "$d/info.txt" | head -1)
    if [ -n "$tag" ] && [ "$t" = "$tag" ]; then :
    elif [ -n "$nic" ] && [ "$(gbe_mac "$d/dump1.bin" 2>/dev/null)" = "$nic" ]; then :
    else continue; fi
    verify_dir "$d" >/dev/null 2>&1 && STOCK_DIR=$d                # последний по имени = самый свежий
  done
  [ -n "$STOCK_DIR" ]
}

pick_rom_dir() {                       # выбор образа: libreboot/, libreboot-lowfreq-666/ ...
  local dirs=() d i=1 c
  for d in "$SCRIPT_DIR"/libreboot*/; do
    [ -f "${d}libreboot.rom" ] && dirs+=("${d%/}")
  done
  if [ "${#dirs[@]}" -eq 0 ]; then bad "образов нет: папки libreboot*/ на разделе DUMP пусты"; return 1; fi
  if [ "${#dirs[@]}" -eq 1 ]; then LB_DIR=${dirs[0]}; return 0; fi
  echo "  Доступные образы:"
  for d in "${dirs[@]}"; do
    printf '  %d) %s\n' "$i" "$(basename "$d")"
    [ -f "$d/libreboot.info" ] && sed 's/^/       /' "$d/libreboot.info"
    i=$((i + 1))
  done
  printf 'Номер образа (0 — отмена): '
  read -r c || return 1
  case "$c" in ''|*[!0-9]*) return 1 ;; esac
  [ "$c" -ge 1 ] && [ "$c" -le "${#dirs[@]}" ] || return 1
  LB_DIR=${dirs[$((c - 1))]}
}

do_flash() {
  title "ЗАПИСЬ LIBREBOOT — без внешнего программатора откатиться нельзя"
  need_flashprog || return 1
  if [ "$(id -u)" != 0 ]; then bad "нужен root"; return 1; fi

  pick_rom_dir || return 1
  local rom=$LB_DIR/libreboot.rom sumf=$LB_DIR/libreboot.rom.sha256 tag model nic a fwvendor
  tag=$(dmi system-serial-number); model=$(dmi system-product-name); nic=$(nic_mac)
  fwvendor=$(dmi bios-vendor)
  find_stock_dump "$tag" "$nic" || { bad "нет ПРОВЕРЕННОГО дампа стокового BIOS этой машины (по Service Tag '$tag' или MAC '$nic') — запись запрещена"; return 1; }
  ok "стоковый дамп: $(basename "$STOCK_DIR") (машина опознана)"
  local stock_tag; stock_tag=$(sed -n 's/^Service Tag:  //p' "$STOCK_DIR/info.txt" | head -1)
  [ -n "$stock_tag" ] || { bad "в info.txt дампа нет Service Tag"; return 1; }
  case "$model" in *9020*) ok "модель: $model" ;; *) warn "dmidecode показывает модель '$model' (под Libreboot это возможно); машина опознана по дампу" ;; esac

  echo "  Образ: $rom"
  [ -f "$rom" ] || { bad "образа нет — его готовят на маке (папка libreboot/ на разделе DUMP)"; return 1; }
  [ "$(fsize "$rom")" = "$EXPECTED_SIZE" ] || { bad "размер образа $(fsize "$rom") ≠ $EXPECTED_SIZE"; return 1; }
  if [ ! -f "$sumf" ] || [ "$(sha "$rom" | awk '{print $1}')" != "$(awk '{print $1}' "$sumf")" ]; then
    bad "SHA-256 образа не совпал с $sumf — файл повреждён"; return 1
  fi
  ok "размер и SHA-256 образа в порядке"
  [ "$(od -An -tx1 -j16 -N4 "$rom" | tr -d ' \n')" = "5aa5f00f" ] || { bad "в образе нет Flash Descriptor"; return 1; }
  show_regions "$rom" || { bad "в образе пустой ME или BIOS — inject не выполнен? запись запрещена"; return 1; }

  if cmp -s "$rom" "$STOCK_DIR/dump1.bin"; then bad "образ идентичен стоковому дампу — это не Libreboot"; return 1; fi
  if [ "$(region_sig "$rom")" = "$(region_sig "$STOCK_DIR/dump1.bin")" ]; then
    ok "раскладка регионов совпадает со стоковой"
  else
    warn "раскладка регионов образа ОТЛИЧАЕТСЯ от стоковой"
    confirm "Продолжить всё равно?" || return 1
  fi
  local m_rom m_stock
  m_rom=$(gbe_mac "$rom"); m_stock=$(gbe_mac "$STOCK_DIR/dump1.bin")
  echo "  MAC в образе: $m_rom   |   MAC в стоковом дампе: $m_stock"
  if [ "$m_rom" != "$m_stock" ]; then
    warn "MAC отличается от родного"
    confirm "Продолжить с другим MAC?" || return 1
  fi
  [ -f "$LB_DIR/libreboot.info" ] && sed 's/^/  /' "$LB_DIR/libreboot.info"

  if [ "$PROBED" != 1 ]; then do_probe || return 1; fi

  echo
  warn "Если запись оборвётся и машина не загрузится, вернуть её можно только внешним программатором."
  warn "До конца записи не выключайте машину, не трогайте кабель питания и не закрывайте меню."
  confirm "Стоковый дамп лежит минимум в двух других местах (не только на этой флешке)?" || return 1
  printf 'Для подтверждения введите Service Tag этой машины (%s): ' "$stock_tag"
  read -r a || return 1
  [ "$a" = "$stock_tag" ] || { bad "не совпало — отмена"; return 1; }
  confirm "ПОСЛЕДНЕЕ ПОДТВЕРЖДЕНИЕ. Прошить Libreboot прямо сейчас?" || return 1

  local log rc
  log="$DUMP_ROOT/flash-$(date +%Y%m%d-%H%M).log"
  echo; echo "  --- запись (не трогайте машину, несколько минут) ---"
  fp_run -w "$rom" 2>&1 | tee "$log"; rc=${PIPESTATUS[0]}
  sync
  echo
  if [ "$rc" -eq 0 ] && grep -q 'VERIFIED' "$log"; then
    printf '%s  ЗАПИСЬ ЗАВЕРШЕНА И ПРОВЕРЕНА (VERIFIED).%s\n' "$G$B" "$N"
    case "$fwvendor" in
    *oreboot*|*ibreboot*)
      echo "  Сейчас работает Libreboot (не стоковый BIOS): обычное выключение/перезагрузка безопасны."
      echo "  Пункт 9 — перезагрузка. Джампер не нужен. Лог записи: $log"
      return 0 ;;
    esac
    WRITTEN=1
    echo "  Дальше СТРОГО по порядку:"
    echo "    1. НЕ выключайте через систему и НЕ перезагружайте."
    echo "    2. Выдерните шнур питания из розетки (стоковый BIOS при выключении может"
    echo "       записать EFI-переменные и испортить Libreboot)."
    echo "    3. Подождите 10 секунд, снимите джампер SERVICE_MODE."
    echo "    4. Подключите питание и включайте. Лог записи: $log"
  else
    printf '%s  ЗАПИСЬ НЕ ПОДТВЕРЖДЕНА (код %s).%s\n' "$R$B" "$rc" "$N"
    echo "  НЕ выключайте и НЕ перезагружайте машину! Пока система жива, повторите запись"
    echo "  (пункт 7 ещё раз). Если ошибка повторяется — сохраните лог и пришлите его:"
    echo "  $log"
    return 1
  fi
}

# ---------------------------------------------------------------- прочее
do_all() {
  do_check
  confirm "Дальше: подготовка (rmmod + flashprog). Продолжить?" || return
  do_setup
  confirm "Дальше: поиск SPI-чипа. Продолжить?" || return
  do_probe || return
  confirm "Дальше: снятие и проверка дампа. Продолжить?" || return
  do_dump
}

do_power() {
  if [ "$WRITTEN" = 1 ]; then
    warn "Libreboot записан: выключать/перезагружать через систему НЕЛЬЗЯ. Выдерните шнур питания из розетки."
    return
  fi
  echo "  1) перезагрузить   2) выключить   0) назад"
  printf 'Выбор: '; local c; read -r c || return
  case "$c" in
    1) confirm "Перезагрузить?" && sync && reboot ;;
    2) confirm "Выключить?"     && sync && poweroff ;;
  esac
}

if [ "${TERM:-}" = linux ]; then
  setfont ter-v16n 2>/dev/null || setfont cyr-sun16 2>/dev/null
fi

while :; do
  printf '\n%s┌─ Дамп BIOS · OptiPlex 9020 SFF ──────────────────────────┐%s\n' "$B" "$N"
  cat <<'MENU'
   a) Всё по порядку (1 → 2 → 3 → 4) с подтверждением шагов
   1) Проверить окружение
   2) Подготовить: rmmod spi-intel-platform + установить flashprog
   3) Найти SPI-чип (без чтения)
   4) Снять 3 дампа и проверить
   5) Проверить сохранённые дампы
   6) Скопировать дампы (USB / сеть)
   7) ПРОШИТЬ Libreboot (запись!)
   8) Оболочка (выход: exit)
   9) Перезагрузка / выключение
   0) Выход
MENU
  printf 'Выбор: '
  read -r choice || exit 0
  case "$choice" in
    a|A) do_all; pause ;;
    1) do_check; pause ;;
    2) do_setup; pause ;;
    3) do_probe; pause ;;
    4) do_dump; pause ;;
    5) do_verify_saved; pause ;;
    6) do_copy; pause ;;
    7) do_flash; pause ;;
    8) bash -i ;;
    9) do_power ;;
    0|q|Q) exit 0 ;;
    *) warn "нет такого пункта" ;;
  esac
done
