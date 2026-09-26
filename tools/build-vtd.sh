#!/bin/bash
# macOS + Docker: две экспериментальные сборки Libreboot для OptiPlex 9020 SFF (стандартная частота памяти):
#   libreboot-nodmar/          при iommu=Disable (CMOS) coreboot НЕ создаёт ACPI-таблицу DMAR — как с i3 без VT-d
#   libreboot-nodmar-noturbo/  то же + Turbo выключен (disable_turbo вместо enable_turbo)
# Зачем: Windows 10 виснет сразу после загрузки boot.wim с i7-4790K; с i3 грузится. По логам coreboot
# отличаются только DMAR (есть даже при iommu=Disable, пустая) и Turbo.
# Основа и конвейер — как в build-lowfreq.sh (Docker x86-64, 40-90 мин). Рабочий образ libreboot/ не трогается.
set -euo pipefail
TOOLS=$(cd "$(dirname "$0")" && pwd)
MAC=${MAC:?"задайте MAC=xx:xx:xx:xx:xx:xx (MAC сетевой карты этой платы)"}
WORK=${WORK:-$HOME/Downloads/libreboot-build}
BOARD=dell9020sff_nri_12mb
VARIANT=seabios_${BOARD}_libgfxinit_corebootfb.rom
die() { echo "ОШИБКА: $*" >&2; exit 1; }
[ -d "$WORK/src/src/coreboot/default" ] || die "нет исходников в $WORK/src"
docker info >/dev/null 2>&1 || die "Docker не запущен"
mkdir -p "$WORK/out-vtd"; rm -f "$WORK/out-vtd/"*.tar.xz
cat > "$WORK/build-vtd-in-container.sh" <<'INNER'
set -eu
export DEBIAN_FRONTEND=noninteractive
echo "### apt update"; apt-get update -qq
pkgs=$(sh -c '. /in/src/config/dependencies/debian; printf "%s" "$pkglist"')
avail=""
for p in $pkgs; do apt-cache show "$p" >/dev/null 2>&1 && avail="$avail $p" || echo "### пропускаю: $p"; done
echo "### apt install (долго)"
apt-get install -y -qq --no-install-recommends $avail patch python3 > /tmp/apt.log 2>&1 || { tail -25 /tmp/apt.log; exit 1; }
useradd -m lb; cp -r /in/src /home/lb/lbmk; chown -R lb:lb /home/lb
CB=/home/lb/lbmk/src/coreboot/default

echo "### патч 1: без DMAR при iommu=Disable"
python3 - "$CB/src/northbridge/intel/haswell/acpi.c" <<'PY'
import sys; p=sys.argv[1]; s=open(p).read()
s=s.replace('#include <types.h>\n', '#include <types.h>\n#include <option.h>\n', 1)
old='\tif (capid0_a & VTD_DISABLE)\n\t\treturn current;\n\n\tacpi_dmar_t'
assert old in s, 'DMAR anchor not found'
s=s.replace(old, '\tif (capid0_a & VTD_DISABLE)\n\t\treturn current;\n\n\t/* No DMAR at all when the IOMMU is disabled (Windows hangs on an empty one) */\n\tif (!get_uint_option("iommu", 1))\n\t\treturn current;\n\n\tacpi_dmar_t', 1)
open(p,'w').write(s)
PY
grep -n 'get_uint_option\|option.h' $CB/src/northbridge/intel/haswell/acpi.c

echo "### упрощаю сборку: один видеорежим (corebootfb), без GRUB/U-Boot/memtest"
B=/home/lb/lbmk/config/coreboot/$BOARD
rm -f "$B/config/libgfxinit_txtmode"
sed -i 's/^payload_grub=.*/payload_grub="n"/; s/^payload_memtest=.*/payload_memtest="n"/; /^payload_uboot=/d; s/^build_depend=.*/build_depend="seabios\/default"/' "$B/target.cfg"
su lb -c "git config --global user.name lb && git config --global user.email lb@localhost"
su lb -c "cd ~/lbmk && make -C util/nvmutil >/dev/null && cp config/ifd/dell9020mt/gbe /tmp/gbe.bin && util/nvmutil/nvm /tmp/gbe.bin setmac $MAC >/dev/null"

build_one() {   # $1 — имя выходного архива
  echo "### сборка coreboot: $1 (долго)"
  su lb -c "cd ~/lbmk && rm -rf bin/$BOARD elf/coreboot/default/$BOARD && ./mk -b coreboot $BOARD"
  su lb -c "cd ~/lbmk && for r in bin/$BOARD/*.rom; do elf/coreboot/default/ifdtool -i GbE:/tmp/gbe.bin \"\$r\" -O \"\$r.new\" && mv \"\$r.new\" \"\$r\"; done; ls -la bin/$BOARD"
  su lb -c "cd ~/lbmk && tar -cJf /tmp/$1.tar.xz bin/$BOARD"
  cp /tmp/$1.tar.xz /out/$1.tar.xz
}
build_one nodmar

echo "### патч 2: Turbo выключен"
sed -i 's/^\tenable_turbo();$/\tdisable_turbo();/' $CB/src/cpu/intel/haswell/haswell_init.c
grep -n 'able_turbo();' $CB/src/cpu/intel/haswell/haswell_init.c
build_one nodmar-noturbo
echo "### DONE"
INNER
docker run --rm --platform linux/amd64 -e MAC="$MAC" -e BOARD="$BOARD" -v "$WORK":/in:ro -v "$WORK/out-vtd":/out debian:bookworm bash /in/build-vtd-in-container.sh 2>&1 | tee "$WORK/vtd-build.log"
for v in nodmar nodmar-noturbo; do
  [ -s "$WORK/out-vtd/$v.tar.xz" ] || die "нет результата $v, см. $WORK/vtd-build.log"
  OUTDIR="$TOOLS/libreboot-$v" VARIANT="$VARIANT" MAC="$MAC" bash "$TOOLS/build-libreboot.sh" --post "$WORK/out-vtd/$v.tar.xz"
done
echo "ГОТОВО: $TOOLS/libreboot-nodmar/ и $TOOLS/libreboot-nodmar-noturbo/"
