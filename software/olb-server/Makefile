# olb-server
#
#   make                         olb-server for the host (or CC=... for a target)
#   make CC=arm-linux-gnueabihf-gcc LDFLAGS=-static
#                                static armhf binary for the board
#   make sim                     olb-server-sim: server + Verilator model of the
#                                gateware (needs verilator), for tests without a board
#   make install DESTDIR=...     installs olb-server to $(PREFIX)/bin
#
# SPDX-License-Identifier: Apache-2.0

CC       ?= gcc
CXX      ?= g++
CFLAGS   ?= -O2
# Kept separate so that CFLAGS=... on the command line does not drop them
OLB_CFLAGS := -Wall -Wextra -std=gnu99
CXXFLAGS ?= -O2
LDFLAGS  ?=
PREFIX   ?= /usr
VERILATOR ?= verilator

VERSION  ?= $(shell git describe --tags --always --dirty 2>/dev/null || echo 1.0)

SRC_DIR  := src
GW_DIR   := ../../gateware/rtl
SIM_OBJ  := build-sim

SERVER_SRC := $(SRC_DIR)/olb_server.c $(SRC_DIR)/backend_devmem.c
SERVER_HDR := $(SRC_DIR)/olb_proto.h $(SRC_DIR)/olb_backend.h

RTL := $(wildcard $(GW_DIR)/core/*.v) $(GW_DIR)/la_rst_sync.v $(GW_DIR)/logic_analyzer_axi.v

# Channel count of the simulated core (16, 24 or 32)
SIM_CHANNELS ?= 16

.PHONY: all sim clean install

all: olb-server

olb-server: $(SERVER_SRC) $(SERVER_HDR)
	$(CC) $(CFLAGS) $(OLB_CFLAGS) -DOLB_SERVER_VERSION='"$(VERSION)"' -o $@ $(SERVER_SRC) $(LDFLAGS)

#-----------------------------------------------------------------
# Simulation build
#-----------------------------------------------------------------
$(SIM_OBJ)/Vlogic_analyzer_axi__ALL.a: $(RTL)
	$(VERILATOR) --cc --build -j 0 -O3 --Mdir $(SIM_OBJ) \
		-Wno-fatal -Wno-lint -Wno-style -Wno-PINCONNECTEMPTY \
		-I$(GW_DIR)/core --top-module logic_analyzer_axi \
		-GNUM_CHANNELS=$(SIM_CHANNELS) $(RTL)

VERILATOR_ROOT_DIR := $(shell $(VERILATOR) --getenv VERILATOR_ROOT 2>/dev/null)

sim: olb-server-sim

olb-server-sim: $(SIM_OBJ)/Vlogic_analyzer_axi__ALL.a sim/backend_sim.cpp $(SERVER_SRC) $(SERVER_HDR)
	$(CC) $(CFLAGS) $(OLB_CFLAGS) -DOLB_WITH_SIM -DOLB_SERVER_VERSION='"$(VERSION)-sim"' \
		-c $(SRC_DIR)/olb_server.c -o $(SIM_OBJ)/olb_server.o
	$(CC) $(CFLAGS) $(OLB_CFLAGS) -c $(SRC_DIR)/backend_devmem.c -o $(SIM_OBJ)/backend_devmem.o
	$(CXX) $(CXXFLAGS) -std=c++17 -DOLB_WITH_SIM -I$(SRC_DIR) -I$(SIM_OBJ) \
		-I$(VERILATOR_ROOT_DIR)/include -I$(VERILATOR_ROOT_DIR)/include/vltstd \
		-c sim/backend_sim.cpp -o $(SIM_OBJ)/backend_sim.o
	$(CXX) -o $@ $(SIM_OBJ)/olb_server.o $(SIM_OBJ)/backend_devmem.o \
		$(SIM_OBJ)/backend_sim.o $(SIM_OBJ)/Vlogic_analyzer_axi__ALL.a \
		$(SIM_OBJ)/libverilated.a -pthread -latomic

install: olb-server
	install -D -m 0755 olb-server $(DESTDIR)$(PREFIX)/bin/olb-server

clean:
	rm -rf olb-server olb-server-sim $(SIM_OBJ)
