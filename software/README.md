# Программная часть: olb-server и драйвер libsigrok `olb-zynq`

```
 ПК                                   Плата Zynq-7010
┌──────────────────────────┐         ┌──────────────────────────────────────────┐
│ PulseView / sigrok-cli   │         │ olb-server ── /dev/mem ──┬─ регистры (GP0) │
│   └ libsigrok            │  TCP    │                          │                 │
│       └ драйвер olb-zynq ├────────►│  порт 7300               └─ буфер в DDR    │
└──────────────────────────┘         │                             (S_AXI_HP0)    │
                                     │ PL: logic_analyzer_axi ◄── пробники        │
                                     └──────────────────────────────────────────┘
```

- **`olb-server`** работает на плате. Через `/dev/mem` управляет ядром
  `logic_analyzer_axi` и по TCP отдаёт регистры и содержимое буфера. Физические
  адреса знает только он: клиент видит буфер со смещения 0, а запросы за его
  пределы отклоняются. Поэтому по сети нельзя заставить PL писать в
  произвольную память.
- **Драйвер `olb-zynq`** встраивается в libsigrok. PulseView и sigrok-cli
  работают с платой как с обычным логическим анализатором. Драйвер собирается и
  с релизной libsigrok 0.5.2 (её используют Debian, Ubuntu и фид OpenWrt), и с
  текущей веткой master.

| Каталог | Что внутри | Лицензия |
|---|---|---|
| `olb-server/` | сервер, backend симуляции, OpenWrt-пакет | Apache-2.0 |
| `libsigrok/` | драйвер `olb-zynq`, скрипты встраивания и сборки | GPL-3.0-or-later |
| `la_test/` | утилита bring-up без sigrok | Apache-2.0 |
| `alpine/` | пакеты `.apk` для Alpine и патч DTS для Antminer S9 | Apache-2.0 |
| `tests/` | протокольный, сквозной тесты и проверки защит | Apache-2.0 |

## 1. Плата

### Резервирование памяти под буфер

PL пишет в DDR через S_AXI_HP0 мимо кэшей и MMU, поэтому регион нужно убрать
из-под управления ядра Linux. В device tree:

```dts
/ {
	reserved-memory {
		#address-cells = <1>;
		#size-cells = <1>;
		ranges;

		la_buffer: la_buffer@1f000000 {
			reg = <0x1f000000 0x01000000>;   /* 16 МБ в конце 512 МБ DDR */
			no-map;
		};
	};
};
```

Адрес и размер выберите под свою плату; размер — кратный 32 байтам.
Регистры ядра — по адресу из Address Editor (в BD-скрипте `0x43C0_0000`).

### Установка

**OpenWrt-пакет.** Подключите каталог как пакет в дерево OpenWrt:

```sh
ln -s /path/to/open-logic-bit/software/olb-server/openwrt package/olb-server
make menuconfig          # Utilities → olb-server, olb-la-test
make package/olb-server/compile
```

Готовые `.ipk`, собранные SDK OpenWrt 23.05 для `zynq/generic`, есть в
артефактах CI (`openwrt-23.05-zynq-ipk`). Настройки — `/etc/config/olb-server`:

```
config olb-server 'main'
	option enabled '1'
	option listen '0.0.0.0'
	option port '7300'
	option reg_base '0x43c00000'
	option buf_base '0x1f000000'
	option buf_size '0x01000000'
	option sample_hz '100000000'
```

```sh
/etc/init.d/olb-server enable
/etc/init.d/olb-server start
logread -e olb-server
```

**Alpine (Antminer S9, `alpine_linux_manual`).** Пакеты `olb-server`,
`olb-server-openrc`, `olb-la-test` и патч DTS с буфером на `0x0d000000` —
[`alpine/README.md`](alpine/README.md). Готовые `.apk` — артефакт CI
`alpine-3.25-armv7-apk`.

**Статический бинарник.** Артефакт CI `olb-server-armhf` — статически
слинкованный ARMv7, работает и на OpenWrt (musl), и на glibc-дистрибутивах:

```sh
olb-server --reg-base 0x43c00000 --buf-base 0x1f000000 --buf-size 0x01000000
```

До первого обращения к PL сервер (и `olb-la-test`) проверяет:
- что bitstream загружен: `/sys/class/fpga_manager/*/state` = `operating`;
  доступ к пустой PL вешает процессор. Ключ `-P` отключает проверку;
- что буфер не пересекается с `System RAM` в `/proc/iomem`, то есть
  зарезервирован с `no-map`.

Затем сервер записывает окно буфера в ядро и проверяет `STS.BUF_ERR`. При любой
ошибке он сообщает о ней и завершается.

**Ширина HP-порта.** Если ядро стоит на 32-битном HP, а загрузчик не выполняет
`ps7_init` дизайна (SPL Alpine для S9 оставляет все HP 64-битными), каждое
второе слово в DDR будет неверным. `--afi32 <n>` выставляет `32BitEn` порта
`n` при старте. Проверка тракта: `olb-la-test -t -c 32` сверяет каждое слово
встроенного счётчика. Подробности — `gateware/docs/PORTS.md`, «Ширина
HP-порта».

Ключ `-l 127.0.0.1` ограничивает доступ самой платой. Аутентификации в
протоколе нет, поэтому сервер не стоит открывать за пределы доверенной сети.

## 2. ПК

### Linux: штатный PulseView + собранная libsigrok

Артефакт CI `libsigrok-0.5.2-ubuntu24.04-x86_64` — это libsigrok 0.5.2 со
всеми драйверами Ubuntu плюс `olb-zynq`. Он заменяет системную
`libsigrok.so.4` под PulseView 0.4.2 из репозитория, пересобирать PulseView не
нужно. CI проверяет это на каждом коммите: запускает штатный PulseView с этой
библиотекой и убеждается, что тот находит и открывает устройство.

```sh
tar xzf libsigrok-olb-zynq-0.5.2-ubuntu24.04-x86_64.tar.gz
LD_LIBRARY_PATH=$PWD/sigrok-0.5.2/lib pulseview
```

В PulseView: **Connect to Device** → драйвер **open-logic-bit on Zynq
(olb-server)** → интерфейс **TCP/IP**, протокол **Raw TCP**, адрес платы,
порт 7300 → **Scan for devices**. Можно и сразу из командной строки:

```sh
LD_LIBRARY_PATH=$PWD/sigrok-0.5.2/lib pulseview -d olb-zynq:conn=tcp/192.168.1.10/7300
```

Тот же архив содержит sigrok-cli 0.7.2:

```sh
export LD_LIBRARY_PATH=$PWD/sigrok-0.5.2/lib
sigrok-0.5.2/bin/sigrok-cli -d olb-zynq:conn=tcp/192.168.1.10/7300 --scan
sigrok-0.5.2/bin/sigrok-cli -d olb-zynq:conn=tcp/192.168.1.10/7300 \
    -c samplerate=25M --samples 1M -t D3=r -o capture.sr
```

Артефакт `libsigrok-master-…` — то же самое на текущей ветке (0.6.0-git) с
sigrok-cli 0.8 и декодерами протоколов.

На других дистрибутивах собирайте сами:

```sh
software/libsigrok/build.sh 0.5.2 $HOME/olb-sigrok all-drivers
```

Скрипт берёт исходники sigrok на зафиксированных ревизиях, встраивает драйвер
(`integrate.sh`) и ставит всё в указанный префикс. Зависимости — те же, что в
шаге `Install build dependencies` в `.github/workflows/ci.yml`.

### Windows: собранный PulseView

Штатный PulseView для Windows не подходит. Его собирают через MXE статически,
libsigrok сидит внутри `pulseview.exe`, и драйвер в него не подложить. Поэтому
CI собирает PulseView целиком: артефакт `pulseview-olb-windows-x86_64`, архив
`PulseView-olb-windows-x86_64.zip`.

```
PulseView-olb/
  bin/pulseview.exe     PulseView 0.5.0-git, все DLL, плагины Qt, qt.conf
  bin/sigrok-cli.exe    sigrok-cli 0.8.0-git
  lib/python3.x/        стандартная библиотека Python для декодеров
  share/libsigrokdecode декодеры протоколов
```

Установка не нужна: распакуйте архив куда угодно и запустите
`bin\pulseview.exe`. Подключение то же, что в Linux: **Connect to Device** →
**open-logic-bit on Zynq (olb-server)** → **TCP/IP** → **Raw TCP** → адрес
платы, порт 7300 → **Scan for devices**.

```bat
bin\pulseview.exe -d olb-zynq:conn=tcp/192.168.1.10/7300
bin\sigrok-cli.exe -d olb-zynq:conn=tcp/192.168.1.10/7300 --scan
```

Сборка — `software/libsigrok/build-windows.sh` в оболочке MSYS2 UCRT64. Список
пакетов MSYS2 — в задаче `windows` в `.github/workflows/ci.yml`. Скрипт берёт те
же ревизии, что `build.sh`, и PulseView `af02198`. В CMake PulseView убирается
ветка, рассчитанная на статический Qt из MXE. Потом в одну папку собирается
всё, что загружают exe, плагины и модули Python.

Что CI проверяет после сборки, предварительно спрятав MSYS2, чтобы ничего не
подтянулось из него:
- `sigrok-cli -L` видит `olb-zynq` и декодеры, Python берётся из папки;
- сквозной тест `tests/e2e_fake.sh`: скан, частоты, побитовая проверка
  захвата на трёх частотах, точный лимит, тестовый режим, недоступный сервер.
  Вместо платы — `tests/fake_olb_server.py`, модель ядра на уровне протокола,
  потому что симуляция Verilator под Windows не собирается;
- `pulseview -V` видит драйвер и декодеры, а с `-d olb-zynq:...` находит
  устройство и открывает его.

### Строка подключения

| Форма | Где |
|---|---|
| `tcp/<host>/<port>` | основная, её же выводит скан |
| `tcp-raw/<host>/<port>` | так её формирует диалог PulseView |
| `<host>:<port>` | только API и PulseView: в sigrok-cli `:` разделяет опции |
| `<host>` | порт 7300 |

Без строки подключения драйвер сеть не сканирует.

## 3. Возможности драйвера

| Параметр | Значения |
|---|---|
| Частота | базовая (100 МГц) / 1…16; предлагаются только делящие её нацело: 100, 50, 25, 20, 12,5, 10, 6,25 МГц |
| Каналы | 16, 24 или 32 — сколько сообщает ядро (`NUM_CHANNELS`) |
| Ширина захвата | выбирается автоматически по старшему включённому каналу: 16 / 24 / 32 бита. Чем уже, тем сильнее RLE-сжатие |
| Лимит | `limit_samples`, точный, в том числе внутри серии RLE. Без лимита — до заполнения буфера или до остановки |
| Триггеры | один уровень: `0`, `1`, `r`, `f` на любых каналах в пределах ширины, условия объединяются по И |
| Предыстория | нет: запись начинается с триггера |
| Тестовый режим | `test_mode=counter` — встроенный генератор ядра вместо пробников |

Где ставится метка триггера. По фронту ядро первой записывает серию **перед**
фронтом, поэтому метка стоит после неё — ровно на фронте. По уровню первая
записанная серия уже удовлетворяет условию, и метка стоит на нулевом сэмпле.

При остановке пользователем (Stop в PulseView, клавиша в sigrok-cli) драйвер
останавливает ядро, ждёт `STS.BUSY = 0` и выгружает всё, что успело
записаться.

Захват с RLE работает так: в буфер пишутся серии одинаковых значений, поэтому
время, которое помещается в буфер, зависит от активности сигналов, а не от
частоты. Медленный UART на 100 МГц занимает почти столько же места, сколько
на 6,25 МГц.

## 4. Протокол

TCP, один клиент одновременно. Все поля — 32 бита, little-endian.
Запрос — `cmd, a, b` (12 байт), ответ начинается со статуса.

| `cmd` | Запрос | Ответ после статуса |
|---|---|---|
| 1 `HELLO` | — | `magic = 0x5A424C4F` («OLBZ»), `version = 1`, `buf_size`, `sample_hz`, `flags` |
| 2 `READ32` | `a` — смещение регистра 0x00…0x20 | значение |
| 3 `WRITE32` | `a` — смещение, `b` — значение | — |
| 4 `READ_MEM` | `a` — смещение в буфере, `b` — длина (≤ 1 МБ, кратна 4) | длина, данные |

Статусы: 0 — OK, 1 — неизвестная команда, 2 — неверный аргумент, 3 — ошибка
ввода-вывода.

`BASE`, `END` и `CURRENT` передаются как смещения в буфере: сервер добавляет
физическую базу при записи и вычитает при чтении. Запись `BASE`/`END` за
пределы буфера отклоняется со статусом 2. Когда клиент отключается, сервер
останавливает захват. Карта регистров — в
[`gateware/README.md`](../gateware/README.md#карта-регистров).

Эталонная реализация клиента — `tests/olb_client.py`.

## 5. Тесты без платы

`olb-server-sim` — тот же сервер, но вместо `/dev/mem` у него настоящий RTL
`logic_analyzer_axi`, собранный Verilator'ом, с моделями шины AXI-Lite и
HP-порта. Источник сигнала: `--sim-pattern counter` (значение = номер такта / 4,
позволяет проверить каждый сэмпл) или `uart` (D0 — UART 1 Мбод с текстом,
D1 — меандр, D2 — строб).

```sh
make -C software/olb-server sim
software/olb-server/olb-server-sim -p 7300 &
python3 software/tests/olb_client.py selftest
SIGROK_CLI=... LD_LIBRARY_PATH=... sh software/tests/e2e_sigrok.sh
```

Сквозной тест `e2e_sigrok.sh` проходит всю цепочку
sigrok-cli → libsigrok → `olb-zynq` → TCP → сервер → RTL и проверяет:

- скан и список частот;
- побитово каждый сэмпл на 100 / 25 / 6,25 МГц;
- точный нечётный лимит, который режет серию RLE;
- позицию триггера по фронту, по спаду и по уровню;
- встроенный тестовый генератор;
- остановку пользователем с выгрузкой захваченного;
- декодирование UART через libsigrokdecode;
- поведение при недоступном сервере.

В CI тест гоняется на обеих версиях libsigrok.

С `olb-server-sim` можно подключить и PulseView — так удобно разбираться с
драйвером без платы.

Проверки, которые относятся к настоящей плате, идут без неё:
- `tests/pl_check.sh` — отказ на пустой PL по поддельному
  `/sys/class/fpga_manager`;
- `tests/devmem_file_test.sh` — `olb-la-test` и сервер, собранные с файлом
  вместо `/dev/mem`: проверка тестового шаблона (включая картину «каждое
  второе слово» при неверной ширине HP), запись `32BitEn` в нужный AFI и отказ
  при буфере внутри `System RAM`. С `CC=arm-linux-gnueabihf-gcc CFLAGS=-static
  RUN=qemu-arm` тест идёт под ARM.

## 6. CI

`.github/workflows/ci.yml`, на каждый push и pull request:

| Задача | Что делает | Артефакт |
|---|---|---|
| Gateware simulation | регрессия RTL (Icarus) + lint (Verilator) | — |
| olb-server | сборка с `-Werror` для хоста и статически для armhf, проверки защит | `olb-server-armhf` |
| OpenWrt package | сборка пакетов SDK OpenWrt 23.05.6 `zynq/generic`, проверка состава ipk | `openwrt-23.05-zynq-ipk` |
| PulseView for Windows | сборка PulseView, sigrok-cli и libsigrok с `olb-zynq` в MSYS2, затем без MSYS2: сквозной тест sigrok-cli против модели сервера, запуск PulseView с подключением | `pulseview-olb-windows-x86_64` |
| Alpine apk | `abuild` в Alpine 3.25 armv7 (qemu) с тестами в `check()`, установка в чистый контейнер, проверка патча DTS на `alpine_linux_manual` и Linux v6.6.164 | `alpine-3.25-armv7-apk` |
| libsigrok 0.5.2 / master | сборка со всеми драйверами, протокольный и сквозной тесты, проверка подмены под штатный PulseView | `libsigrok-*-ubuntu24.04-x86_64` |

На тег `v*` артефакты прикладываются к GitHub Release.
