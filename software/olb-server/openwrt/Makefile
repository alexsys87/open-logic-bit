#
# OpenWrt packages: olb-server (network access to the open-logic-bit
# capture core for sigrok) and olb-la-test (bring-up utility).
#
# Use from this repository: link the directory into the OpenWrt tree,
#   ln -s /path/to/open-logic-bit/software/olb-server/openwrt package/olb-server
#   make menuconfig     (Utilities -> olb-server, olb-la-test)
#   make package/olb-server/compile
# The sources are taken from ../src and ../../la_test of the repository.
#
# SPDX-License-Identifier: Apache-2.0
#

include $(TOPDIR)/rules.mk

PKG_NAME:=olb-server
PKG_VERSION:=1.0
PKG_RELEASE:=1

PKG_LICENSE:=Apache-2.0
PKG_MAINTAINER:=Alexander <alexsys87@users.noreply.github.com>

include $(INCLUDE_DIR)/package.mk

REPO_SW:=$(CURDIR)/..

define Package/olb-server
  SECTION:=utils
  CATEGORY:=Utilities
  TITLE:=open-logic-bit capture core server for sigrok (Zynq)
  URL:=https://github.com/alexsys87/open-logic-bit
endef

define Package/olb-server/description
  Exposes the open-logic-bit logic analyzer core (logic_analyzer_axi in
  the Zynq PL) over TCP for the libsigrok "olb-zynq" driver, so that
  PulseView / sigrok-cli on a PC can capture through the board. Needs a
  reserved-memory region for the capture buffer.
endef

define Package/olb-server/conffiles
/etc/config/olb-server
endef

define Package/olb-la-test
  SECTION:=utils
  CATEGORY:=Utilities
  TITLE:=open-logic-bit capture core bring-up utility
  URL:=https://github.com/alexsys87/open-logic-bit
endef

define Package/olb-la-test/description
  Command line capture into the reserved DDR buffer with a raw / decoded
  dump, for checking the gateware without sigrok.
endef

define Build/Prepare
	mkdir -p $(PKG_BUILD_DIR)/src $(PKG_BUILD_DIR)/la_test_src
	$(CP) $(REPO_SW)/src/* $(PKG_BUILD_DIR)/src/
	$(CP) $(REPO_SW)/../la_test/la_test.c $(PKG_BUILD_DIR)/la_test_src/
endef

define Build/Compile
	$(TARGET_CC) $(TARGET_CFLAGS) $(TARGET_CPPFLAGS) -Wall -std=gnu99 \
		-DOLB_SERVER_VERSION='"$(PKG_VERSION)-$(PKG_RELEASE)"' \
		-o $(PKG_BUILD_DIR)/olb-server \
		$(PKG_BUILD_DIR)/src/olb_server.c $(PKG_BUILD_DIR)/src/backend_devmem.c \
		$(TARGET_LDFLAGS)
	$(TARGET_CC) $(TARGET_CFLAGS) $(TARGET_CPPFLAGS) -Wall \
		-o $(PKG_BUILD_DIR)/olb-la-test $(PKG_BUILD_DIR)/la_test_src/la_test.c \
		$(TARGET_LDFLAGS)
endef

define Package/olb-server/install
	$(INSTALL_DIR) $(1)/usr/sbin $(1)/etc/init.d $(1)/etc/config
	$(INSTALL_BIN) $(PKG_BUILD_DIR)/olb-server $(1)/usr/sbin/
	$(INSTALL_BIN) ./files/olb-server.init $(1)/etc/init.d/olb-server
	$(INSTALL_CONF) ./files/olb-server.config $(1)/etc/config/olb-server
endef

define Package/olb-la-test/install
	$(INSTALL_DIR) $(1)/usr/bin
	$(INSTALL_BIN) $(PKG_BUILD_DIR)/olb-la-test $(1)/usr/bin/
endef

$(eval $(call BuildPackage,olb-server))
$(eval $(call BuildPackage,olb-la-test))
