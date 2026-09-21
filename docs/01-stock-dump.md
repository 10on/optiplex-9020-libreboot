# Dell OptiPlex 9020 SFF — дамп BIOS без программатора

Цель: снять полный дамп стоковой прошивки (12 МБ) средствами самой машины,
через джампер SERVICE_MODE. Запись Libreboot — отдельный этап, здесь только чтение.

Плата в Libreboot: `dell9020sff_nri_12mb`
Поддержка появилась только в версиях **новее 20240126** — релизы старше не подойдут,
собирать из исходников (cbmk) или брать свежий релиз.

---

## 0. Что нужно

- [ ] Джампер-колпачок 2.54 мм (подойдёт с любой старой матери или с CH341A)
- [ ] Live USB с Linux (Arch / Debian live — что угодно, лишь бы не грузиться с внутреннего диска)
- [ ] Флешка или сетевой шар, куда положить дамп
- [ ] Отвёртка + антистатика

---

## 1. SERVICE_MODE джампер

1. Полностью обесточить: выключить, выдернуть кабель из блока питания,
   зажать кнопку питания на 10 секунд (слить остаточное).
2. Снять крышку, найти на плате **2-пиновый гребешок рядом с слотами PCIe**,
   подписан `SERVICE_MODE` (иногда просто `SERVICE`).
3. Надеть колпачок.

**Что он делает:** замыкает HDA_SDO (Soft Descriptor Override). ME отключается
после раннего bringup, а защиты флешки на уровне Flash Descriptor (IFD) снимаются.
То есть регионы ME/Descriptor становятся читаемыми и писаемыми из ОС.

> Не путать с PSWD джампером (сброс пароля) и RTCRST (сброс CMOS) — это другие гребешки.

---

## 2. Загрузка

Грузимся **с live USB**, не с внутреннего диска. Причина — на этапе записи
стоковый BIOS может гадить в файловую систему; и вообще лишний раз не трогаем рабочий диск.

В BIOS:
- [ ] Secure Boot → **Disabled**

В cmdline ядра добавить:

```
iomem=relaxed
```

(в GRUB: на строке с ядром нажать `e`, дописать в конец строки `linux ...`, затем Ctrl+X)

Без этого flashprog упадёт с ошибкой:

```
/dev/mem mmap failed: Operation not permitted
```

---

## 3. Установка flashprog

Нужен именно **flashprog**, не flashrom — Libreboot давно ушёл на форк,
у flashrom бывают проблемы с этими платами.

Arch:
```bash
sudo pacman -Sy flashprog
```

Debian/Ubuntu (если в репе нет — собрать из исходников):
```bash
git clone https://review.sourcearcade.org/flashprog
cd flashprog
make -j$(nproc)
sudo make install
```

Проверка, что чип виден:
```bash
sudo flashprog -p internal:laptop=force_I_want_a_brick,boardmismatch=force
```

Должен определиться SPI-чип и показаться размер. Если пишет, что регионы
недоступны / descriptor locked — джампер не сработал, возвращаемся к шагу 1.

---

## 4. Чтение дампа

Читаем **три раза** в разные файлы:

```bash
sudo flashprog -p internal:laptop=force_I_want_a_brick,boardmismatch=force -r dump1.bin
sudo flashprog -p internal:laptop=force_I_want_a_brick,boardmismatch=force -r dump2.bin
sudo flashprog -p internal:laptop=force_I_want_a_brick,boardmismatch=force -r dump3.bin
```

Сверяем:

```bash
sha256sum dump1.bin dump2.bin dump3.bin
ls -l dump*.bin
```

### Критерии приёмки

- [ ] Все три хэша **совпадают**. Если нет — чтение нестабильное, дальше идти нельзя.
- [ ] Размер = **12582912 байт** (12 МБ).
- [ ] Регион ME не забит нулями/`FF`.

Быстрая проверка, что дамп не пустой:

```bash
# не должно быть сплошных FF в начале
hexdump -C dump1.bin | head -20

# сигнатура Flash Descriptor: 5A A5 F0 0F по смещению 0x10
hexdump -C -s 0x10 -n 4 dump1.bin
```

Если есть ifdtool (из coreboot/util/ifdtool):
```bash
ifdtool -d dump1.bin
```
Покажет раскладку регионов (Descriptor / ME / BIOS / GbE) — удобно убедиться,
что всё вычиталось.

---

## 5. Хранение

Дамп — единственный путь назад. Положить минимум в два места:

```bash
sha256sum dump1.bin > dump1.bin.sha256
```

- [ ] Копия на NAS
- [ ] Копия на отдельную флешку
- [ ] Рядом положить `.sha256` и текстовый файл: дата, модель, Service Tag, версия стокового BIOS

---

## Предупреждения перед этапом записи

**1. EFI-переменные.** Стоковый Dell BIOS пишет EFI-переменные во флешку при
выключении. Это может испортить только что залитый Libreboot ROM и оставить
машину мёртвой. Поэтому после внутренней прошивки из стокового BIOS
**выдёргиваем питание**, а не выключаемся нормально.

**2. Нет программатора — нет отката.** Снять дамп так безопасно, а вот писать
без аварийного варианта — прыжок без парашюта. Если что-то пойдёт не так,
восстановить можно будет только внешним программатором по SPI-клипсе.

Libreboot прямо не рекомендует **CH341A** — он часто подаёт 5 В на 3.3-вольтовый
чип и выжигает его. Нормальный вариант: **Raspberry Pi Pico + клипса SOIC-8**
(суммарно ~$10), прошивка pico-serprog, дальше тот же flashprog.

**3.** После установки Libreboot джампер SERVICE_MODE можно снять.

---

## Ссылки

- Libreboot, инструкция по 9020/7020/XE2/T1700: https://libreboot.org/docs/install/dell9020.html
- Libreboot, внешняя прошивка: https://libreboot.org/docs/install/spi.html
- Общая инструкция по flashprog на хосте: https://libreboot.org/docs/install/
