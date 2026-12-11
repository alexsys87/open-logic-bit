# open-logic-bit на Alpine (Antminer S9)

Пакеты для Alpine Linux, собранного по `alpine_linux_manual`:
- `olb-server` — сервер для драйвера libsigrok `olb-zynq` (PulseView / sigrok-cli по сети);
- `olb-server-openrc` — служба OpenRC и `/etc/conf.d/olb-server`;
- `olb-la-test` — проверка захвата на плате без sigrok.

Отдельно лежит то, что нужно ядру S9: патч DTS с буфером захвата и фрагмент
конфигурации. В репозиторий `alpine_linux_manual` ничего не вносится, всё
подключается через переменные `KERNEL_EXTRA_*`, как другие пакеты для S9.
Модуля ядра нет: сервер работает через `/dev/mem`.

```
software/alpine/
  APKBUILD, olb-server.initd, olb-server.confd   пакеты .apk (abuild)
  build-apk.sh                                   сборка .apk из рабочего дерева репозитория
  s9/patches/0001-ARM-dts-...capture-buffer.patch  DTS: буфер 16 МиБ на 0x0d000000, no-map
  s9/olb.config                                  фрагмент конфигурации ядра
  s9/check-dts.sh                                проверка патча на DTS alpine_linux_manual
```

## 1. Ядро

```sh
O=/home/user/open-logic-bit/software/alpine/s9
cd /home/user/alpine_linux_manual/scripts
KERNEL_EXTRA_PATCH_DIRS="... $O/patches" \
KERNEL_EXTRA_CONFIG="... $O/olb.config" \
sh build-all-antminer-s9.sh
```

**Буфер захвата** — `olb-buffer@d000000`, 16 МиБ на `0x0d000000`, `no-map`.
Ядро в эту память не заходит, а в `/proc/iomem` её нет среди `System RAM`;
`olb-server` это проверяет.

| Регион | Адрес | Чей |
|---|---|---|
| `olb-buffer` | `0x0d000000`, 16 МиБ | этот пакет |
| `bootcount` | `0x0efffff0` | репозиторий |
| `fpga_space` и регионы VGA/CVBS | `0x0f000000`–`0x0fffffff` | репозиторий, пакеты видео |

Почему `0x0d000000`:
- **Не наверху памяти.** U-Boot перемещает себя в последние мегабайты ОЗУ.
  Регион там даёт в `bootm` ошибку `reserving fdt memory region failed ... -17`,
  как было с видеобуфером.
- **Не пересекается с областями загрузки `boot.scr`.** Это bitstream на
  `0x2000000`, `uInitrd` на `0x5000000`, `fit.itb` на `0x6000000`.
- **Initrd и DTB.** U-Boot переносит их ниже `initrd_high` (`0xefff000`). Узлы
  `reserved-memory` он читает и обходит их.

Патч ставит узел перед `bootcount`, вдали от строк `fpga_space`, которые меняют
пакеты VGA и CVBS. Вместе с ними я его не накладывал: этих пакетов в этом
репозитории нет. `check-dts.sh` накладывает патч на DTS из
`alpine_linux_manual` так же, как `build-kernel-antminer-s9.sh`, собирает DTB и
сверяет регион с `olb-server.confd`. CI делает это на каждом коммите.

**Фрагмент конфигурации.**
- `CONFIG_DEVMEM` — доступ к регистрам и буферу. `STRICT_DEVMEM` не мешает: всё
  это вне `System RAM`.
- Менеджер FPGA — для проверки, загружен ли bitstream. В `antminer_s9.config`
  он уже есть; фрагмент только не даёт ему пропасть.

## 2. Пакеты .apk

**Готовые.** CI собирает их на каждом коммите, артефакт
`alpine-3.25-armv7-apk`:
- `olb-server-*.apk`, `olb-server-openrc-*.apk`, `olb-la-test-*.apk`;
- `olb-alpine-3.25-armv7-repo.tar.gz` — каталог `olb/` с `armv7/APKINDEX.tar.gz`
  и публичным ключом, которым CI подписал пакеты.

Ключ CI создаётся заново при каждой сборке. Поэтому либо ставьте его публичную
часть, как ниже, либо соберите пакеты сами своим ключом.

**Своя сборка.** Нужен Alpine той же архитектуры: плата, ARM-chroot под
qemu-user (`PACKAGING.md` в `alpine_linux_manual`) или контейнер
`docker run --platform linux/arm/v7 alpine:3.25`. Пользователь — в группе
`abuild`, с ключом от `abuild-keygen` (`PACKAGING.md`, раздел 3).

```sh
sh software/alpine/build-apk.sh ~/packages
# ~/packages/olb/armv7/olb-server-1.0.0-r0.apk, olb-server-openrc-..., olb-la-test-..., APKINDEX.tar.gz
```

Скрипт упаковывает нужную часть рабочего дерева в
`open-logic-bit-1.0.0.tar.gz` и сам заполняет `sha512sums`. В `check()` пакета
идут тесты `software/tests/pl_check.sh` и `devmem_file_test.sh`. Они проверяют
проверку PL, проверку `System RAM`, проверку тестового шаблона и запись в AFI.
Вместо `/dev/mem` используется файл, тесты выполняются на armv7/musl.

## 3. Установка на плату

```sh
tar xzf olb-alpine-3.25-armv7-repo.tar.gz -C /root
cp /root/olb/*.rsa.pub /etc/apk/keys/
apk add --repository /root/olb olb-server olb-server-openrc olb-la-test
vi /etc/conf.d/olb-server          # адреса, см. ниже
rc-update add olb-server default
rc-service olb-server start
grep olb-server /var/log/messages  # журнал службы (syslog)
```

В PulseView: **Connect to Device** → `open-logic-bit on Zynq (olb-server)` →
**TCP/IP** → **Raw TCP** → адрес платы, порт `7300`. В sigrok-cli:

```sh
sigrok-cli -d olb-zynq:conn=tcp/<ip>/7300 --scan
```

## 4. Что сверить с вашим дизайном

**Адрес регистров (`OLB_REG_BASE`).** По умолчанию `0x43c00000`, как в
блок-дизайне этого репозитория. В дизайне с дополнениями для S9 этот адрес
занят:

| Адрес | Ядро |
|---|---|
| `0x43c00000` | USB, CVBS |
| `0x43c10000` | VGA |
| `0x43c20000` | SDR |
| `0x43c70000` | звук |

Поставьте анализатор, например, на `0x43c80000` и впишите этот адрес в
`/etc/conf.d/olb-server`.

**Ширина HP-порта.** SPL из `alpine_linux_manual` не выполняет `ps7_init`
вашего дизайна. Все HP-порты он оставляет 64-битными: это состояние после
сброса, патч `0004-...keep-S_AXI_HP0-64-bit`.
- **Блок-дизайн этого репозитория** (`create_project_bd.tcl`) ставит HP0 на 64
  бита, и интерконнект сам расширяет 32→64. Делать ничего не нужно.
- **Свой BD, где анализатор делит HP0 с видео.** HP0 64-битный, интерконнект
  ставит конвертер сам.
- **32-битный HP**, например `system_top.v` или отдельный порт, выставленный в
  Vivado на 32. Впишите номер порта в `OLB_AFI32`: сервер при старте выставит
  `32BitEn` в AFI этого порта. Порт, на котором стоит 64-битное видео, так
  трогать нельзя.

**Проверка на плате** (служба остановлена):

```sh
rc-service olb-server stop
olb-la-test -b 0x0d000000 -t -c 32
#   test pattern: all N words correct      — тракт PL → HP → DDR в порядке
#   ... about every other word ...         — ширина HP не совпадает (OLB_AFI32)
```

## 5. Защиты

Сервер и `olb-la-test` до первого обращения к PL проверяют:
- **Состояние FPGA** (`/sys/class/fpga_manager/*/state` = `operating`). На
  пустой PL доступ по AXI вешает процессор, в том числе при автозапуске
  службы. Служба проверяет то же самое в `start_pre`, чтобы
  `rc-service ... start` не делал вид, что всё запустилось. Отключается
  ключом `-P`.
- **Буфер вне `System RAM`** по `/proc/iomem`. Иначе PL писала бы поверх памяти
  ядра.

## Что проверено и что нет

**Проверено:**
- Патч DTS накладывается на `alpine_linux_manual` (`bbbe4d0`) с ядром
  v6.6.164, DTB собирается. Регион не пересекается с остальными и совпадает с
  conf.d.
- Проверки PL, `System RAM`, тестового шаблона и записи в AFI проходят на
  x86_64 и armhf/glibc (qemu). На armv7/musl они идут в `check()` при сборке
  в CI.
- Сборка `.apk` в Alpine 3.25 armv7, установка в чистый контейнер, команда
  запуска из conf.d.

**Не проверено:**
- Плата: загрузка ядра с этим DTS и работа U-Boot с регионом.
- Реальный захват через HP.
- Совместная накладка с патчами VGA/CVBS.
- Блок-дизайн с 64-битным HP0 в Vivado: интерконнект вставляет конвертер, но
  синтез я не запускал.
