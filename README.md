# Dell OptiPlex 9020 SFF → Libreboot

Наработки по переводу домашнего OptiPlex 9020 SFF со стокового Dell BIOS на Libreboot 26.01rev1
(`dell9020sff_nri_12mb`, SeaBIOS) и всему, что после этого пришлось чинить.

## Нахуя

Стоковый Dell BIOS закрытый, и его не поправишь. Libreboot — прошивка, которую можно пересобрать и пропатчить
под своё железо. Это понадобилось сразу: под память на 4 планки и под i7-4790K с Windows 10.

## Зачем этот репо

Чтобы в следующий раз не вспоминать всё по логам. Здесь лежит:

- как снять дамп стокового BIOS без программатора (единственный путь назад);
- как воспроизводимо собрать образ на Mac (Docker, x86-64) с нашим MAC и патчами;
- почему образ именно такой: история подбора памяти и DMAR с логами COM-порта;
- флешка, которая сама грузится в меню дампа/прошивки и не даст прошить чужой или битый образ.

Бинарники (`*.rom`, дампы, ISO) в гит не кладутся, рядом только `sha256` и `libreboot.info`.
Дамп стокового BIOS хранится отдельно (NAS + флешка).

## Этапы (= коммиты)

1. **Дамп стокового BIOS** — [docs/01-stock-dump.md](docs/01-stock-dump.md). Джампер SERVICE_MODE, flashprog, три чтения со сверкой хэшей.
2. **Сборка Libreboot** — [tools/build-libreboot.sh](tools/build-libreboot.sh). Скачивает релиз, проверяет подпись, делает `./mk inject` (ME + MAC) в Docker и проверяет результат.
3. **4 планки на DDR3-1600 не взлетают** — [serial-logs/01-ddr3-1600](serial-logs/01-ddr3-1600). Обучение памяти падает на RcvEn, канал 0, байт 5.
4. **Потолок частоты DRAM** — [tools/lowfreq](tools/lowfreq), [tools/build-lowfreq.sh](tools/build-lowfreq.sh). Патч native raminit Haswell, DDR3-1333.
5. **Подбор памяти** — [serial-logs/02-ddr3-1333](serial-logs/02-ddr3-1333/README.md). 28 ГБ (8+8+8+4) стабильно, 32 ГБ виснет в разных местах.
6. **Флешка-прошивальщик** — [tools/HOWTO.txt](tools/HOWTO.txt), [tools/bios-dump.sh](tools/bios-dump.sh), [tools/build-flasher-iso.sh](tools/build-flasher-iso.sh). Arch live с GRUB i386-pc (SeaBIOS грузит только legacy), инструменты зашиты в ISO, вторая консоль на COM1.
7. **i7-4790K и Windows 10** — [tools/build-vtd.sh](tools/build-vtd.sh). При `iommu=Disable` coreboot всё равно клал пустую DMAR, на ней висла Windows; на i3 без VT-d проблемы нет. Сборки `nodmar` и `nodmar-noturbo`.
8. **Патчи отдельными файлами** — [patches/](patches). DMAR, а также `nvidia-hda.patch` (quirk для HDA-функции NVIDIA, **не проверен на железе**).

## Текущее состояние машины

- Память, по словам Дениса, давно на DDR3-1600 (после замены на Crucial 4×8). **Не подтверждено**: сверить на живой машине (частота в CPU-Z/HWiNFO или `dmidecode -t 17`) и по прошитому ROM.
- Какой из `nodmar` / `nodmar-noturbo` прошит после смены CPU, записью не подтверждено (вероятно `nodmar`).
- Джампер SERVICE_MODE больше не нужен.
- Загрузка только legacy (SeaBIOS), UEFI нет.

## Сборка

Нужны Mac с Docker и исходники Libreboot в `~/Downloads/libreboot-build` (или `WORK=...`).
MAC обязателен, в репо его нет:

```bash
MAC=xx:xx:xx:xx:xx:xx bash tools/build-lowfreq.sh
```

Сборка занимает 40–90 минут, образ появляется в `tools/libreboot-lowfreq-666/libreboot.rom`.

## Сеть

- Работало: на загруженном live Arch тащить инструменты с Mac (`python3 -m http.server` в `tools/` + `curl | tar`), дампы отдавать по `scp` (пункт 6 меню).
- Не сделано: флешка, которая грузит систему по сети. В образе нет iPXE, так что PXE прямо с сетевой карты не заработает. Вариант: маленькая флешка с iPXE, которая по HTTP с Mac тянет ядро и initrd.

## Открытые вопросы

- 32 ГБ: не перебраны все перестановки планок, возможно виновата конкретная планка.
- `nvidia-hda.patch` не собран и не проверен.
- Сетевая флешка (см. выше).
