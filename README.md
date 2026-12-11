# open-logic-bit для Zynq-7010

[![CI](https://github.com/alexsys87/open-logic-bit/actions/workflows/ci.yml/badge.svg)](https://github.com/alexsys87/open-logic-bit/actions/workflows/ci.yml)

Логический анализатор на Zynq-7000: ядро захвата
[ultraembedded/openlogicbit](https://github.com/ultraembedded/openlogicbit),
перенесённое в PL с записью в DDR через S_AXI_HP0, плюс сервер для платы и
драйвер libsigrok, через которые с ним работают PulseView и sigrok-cli.

- до 32 каналов, сэмплирование до 100 МГц, RLE-сжатие в железе;
- буфер в DDR любого размера (через `reserved-memory`);
- триггеры по уровню и фронту на любых каналах;
- PulseView / sigrok-cli по сети: на Linux — штатный PulseView с подменённой
  libsigrok, на Windows — собранный в CI PulseView с драйвером.

| Каталог | Содержимое | Документация |
|---|---|---|
| [`gateware/`](gateware) | RTL ядра и обвязки, скрипты Vivado (BD и RTL-поток), XDC, тестбенчи | [README](gateware/README.md), [подключение портов](gateware/docs/PORTS.md) |
| [`software/`](software) | `olb-server` для платы, драйвер libsigrok `olb-zynq`, пакеты OpenWrt и Alpine, тесты | [README](software/README.md) |

## Быстрый старт

1. **Битстрим.** `vivado -mode batch -source gateware/scripts/create_project_bd.tcl`.
   Перед сборкой подставьте настройки PS7 своей платы и пины пробников
   ([подробно](gateware/README.md#сборка)).
2. **Плата.** Зарезервируйте регион DDR под буфер в device tree, поставьте
   `olb-server` (пакет OpenWrt или Alpine, либо статический бинарник из артефактов CI) и
   запустите его ([подробно](software/README.md#1-плата)).
3. **ПК.** Возьмите из артефактов CI `libsigrok-0.5.2-ubuntu24.04-x86_64`, затем
   `LD_LIBRARY_PATH=…/lib pulseview` → Connect to Device → **open-logic-bit on
   Zynq** → TCP/IP, адрес платы, порт 7300
   ([подробно](software/README.md#2-пк)).

## Проверка

Всё, что можно проверить без платы, проверяется в CI на каждом коммите:

- регрессия RTL из четырёх тестбенчей: модель HP-порта со случайными задержками
  и проверкой протокола, мутационно проверенные тесты старта и стопа;
- сквозной тест sigrok-cli → libsigrok → драйвер → TCP → `olb-server` →
  **настоящий RTL** в Verilator, с побитовой проверкой данных и триггеров, на
  libsigrok 0.5.2 и master;
- сборка OpenWrt-пакета официальным SDK `zynq/generic`;
- сборка `.apk` в Alpine 3.25 armv7 с тестами в `check()` и проверка патча DTS
  для Antminer S9;
- подмена `libsigrok.so.4` под штатный PulseView из Ubuntu;
- сборка PulseView для Windows (MSYS2) и его проверка без MSYS2.

## Лицензии

Аппаратная часть, сервер и тесты — Apache-2.0 (как у исходного проекта,
[`LICENSE`](LICENSE)). Драйвер libsigrok — GPL-3.0-or-later, как сама libsigrok
([`software/libsigrok/COPYING`](software/libsigrok/COPYING)).
