#!/bin/bash
# macOS + Docker: собирает coreboot/Libreboot для OptiPlex 9020 SFF с ОГРАНИЧЕННОЙ частотой памяти.
# Патч lowfreq/0100-*.patch не даёт нативной инициализации памяти поднимать DRAM выше заданной
# частоты, даже если модули позволяют (тайминги приёма на 4 планках на DDR3-1600 не сходятся).
#
#   FREQ=666  (по умолчанию) DDR3-1333    FREQ=533  DDR3-1066
#
# Результат кладётся в dump-tools/libreboot-lowfreq-<FREQ>/ и НЕ трогает рабочий образ libreboot/.
# Контейнер x86-64 (--platform linux/amd64): SeaBIOS собирается x86-компилятором с -m32.
# Долго: 40-90 минут с Rosetta (сборка кросс-компилятора и coreboot внутри контейнера). Нужны Docker и интернет.
#
# Предусловие: один раз выполнен build-libreboot.sh (он скачивает и проверяет исходники lbmk).

set -euo pipefail
TOOLS=$(cd "$(dirname "$0")" && pwd)
FREQ=${FREQ:-666}
MAC=${MAC:?"задайте MAC=xx:xx:xx:xx:xx:xx (MAC сетевой карты этой платы)"}
WORK=${WORK:-$HOME/Downloads/libreboot-build}
BOARD=dell9020sff_nri_12mb
VARIANT=${VARIANT:-seabios_${BOARD}_libgfxinit_corebootfb.rom}
die() { echo "ОШИБКА: $*" >&2; exit 1; }

case "$FREQ" in 666) TCK=TCK_666MHZ ;; 533) TCK=TCK_533MHZ ;; *) die "FREQ должен быть 666 или 533" ;; esac
[ -d "$WORK/src/src/coreboot/default" ] || die "нет исходников в $WORK/src — сначала выполните: bash $TOOLS/build-libreboot.sh"
[ -f "$TOOLS/lowfreq/0100-haswell-raminit-cap-dram-frequency.patch" ] || die "нет патча в $TOOLS/lowfreq/"

docker info >/dev/null 2>&1 || { echo "==> Запускаю Docker Desktop"; open -a Docker; for _ in $(seq 1 40); do docker info >/dev/null 2>&1 && break; sleep 3; done; }
docker info >/dev/null 2>&1 || die "Docker не запущен"

mkdir -p "$WORK/out-lowfreq"; rm -f "$WORK/out-lowfreq/lowfreq.tar.xz"
cp "$TOOLS/lowfreq/0100-haswell-raminit-cap-dram-frequency.patch" "$WORK/lowfreq.patch"

cat > "$WORK/build-in-container.sh" <<'INNER'
set -eu
export DEBIAN_FRONTEND=noninteractive
echo "### apt update"; apt-get update -qq
pkgs=$(sh -c '. /in/src/config/dependencies/debian; printf "%s" "$pkglist"')
avail=""
for p in $pkgs; do
  if apt-cache show "$p" >/dev/null 2>&1; then avail="$avail $p"; else echo "### пропускаю недоступный пакет: $p"; fi
done
echo "### apt install (долго)"
apt-get install -y -qq --no-install-recommends $avail patch > /tmp/apt.log 2>&1 || { echo "APT FAILED:"; tail -25 /tmp/apt.log; exit 1; }
useradd -m lb
cp -r /in/src /home/lb/lbmk
chown -R lb:lb /home/lb

echo "### патч частоты памяти: $TCK"
sed "s/TCK_666MHZ/$TCK/" /in/lowfreq.patch > /tmp/p.patch
su lb -c "cd ~/lbmk/src/coreboot/default && patch -p1 < /tmp/p.patch"
su lb -c "grep -n 'DRAM_TCK_FLOOR' ~/lbmk/src/coreboot/default/src/northbridge/intel/haswell/native_raminit/init_mpll.c"

echo "### упрощаю сборку: один видеорежим (corebootfb), без GRUB/U-Boot/memtest"
B=/home/lb/lbmk/config/coreboot/dell9020sff_nri_12mb
rm -f "$B/config/libgfxinit_txtmode"
sed -i 's/^payload_grub=.*/payload_grub="n"/; s/^payload_memtest=.*/payload_memtest="n"/; /^payload_uboot=/d; s/^build_depend=.*/build_depend="seabios\/default"/' "$B/target.cfg"
cat "$B/target.cfg"; ls "$B/config"

echo "### сборка coreboot (очень долго)"
su lb -c "cd ~/lbmk && git config --global user.name lb && git config --global user.email lb@localhost && ./mk -b coreboot dell9020sff_nri_12mb"

echo "### MAC $MAC"
su lb -c "cd ~/lbmk && make -C util/nvmutil clean >/dev/null && make -C util/nvmutil >/dev/null && cp config/ifd/dell9020mt/gbe /tmp/gbe.bin && util/nvmutil/nvm /tmp/gbe.bin setmac $MAC && util/nvmutil/nvm /tmp/gbe.bin dump | head -5"
su lb -c 'cd ~/lbmk && for r in bin/dell9020sff_nri_12mb/*.rom; do elf/coreboot/default/ifdtool -i GbE:/tmp/gbe.bin "$r" -O "$r.new" && mv "$r.new" "$r"; done; ls -la bin/dell9020sff_nri_12mb'
su lb -c 'cd ~/lbmk && tar -cJf /tmp/lowfreq.tar.xz bin/dell9020sff_nri_12mb'
cp /tmp/lowfreq.tar.xz /out/lowfreq.tar.xz
echo "### DONE"
INNER

echo "==> Сборка в контейнере x86-64 (FREQ=$FREQ, $TCK). Лог: $WORK/lowfreq-build.log"
echo "    (SeaBIOS собирается x86-компилятором, на arm64 он не работает. Для скорости в Docker Desktop"
echo "     включите: Settings -> General -> Use Rosetta for x86_64/amd64 emulation. Без Rosetta сборка идёт в разы дольше.)"
docker run --rm --platform linux/amd64 -e TCK="$TCK" -e MAC="$MAC" -v "$WORK":/in:ro -v "$WORK/out-lowfreq":/out debian:bookworm bash /in/build-in-container.sh 2>&1 | tee "$WORK/lowfreq-build.log"
[ -s "$WORK/out-lowfreq/lowfreq.tar.xz" ] || die "сборка не дала результата, см. $WORK/lowfreq-build.log"

echo "==> Проверяю результат"
OUTDIR="$TOOLS/libreboot-lowfreq-$FREQ" VARIANT="$VARIANT" MAC="$MAC" bash "$TOOLS/build-libreboot.sh" --post "$WORK/out-lowfreq/lowfreq.tar.xz"
echo
echo "ГОТОВО. Образ: $TOOLS/libreboot-lowfreq-$FREQ/libreboot.rom"
echo "Дальше: bash $TOOLS/make-stick.sh --update, потом прошивка (пункт 7 меню)."
