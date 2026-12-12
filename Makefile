include $(TOPDIR)/rules.mk

PKG_NAME:=luci-app-kms
PKG_VERSION:=1.0.0

PKG_LICENSE:=MIT
PKG_MAINTAINER:=ing-Y

PKG_BUILD_DIR:=$(BUILD_DIR)/$(PKG_NAME)-$(PKG_VERSION)
PKG_BUILD_PARALLEL:=1

include $(INCLUDE_DIR)/package.mk

define Package/luci-app-kms
	SECTION:=luci
	CATEGORY:=LuCI
	SUBMENU:=3. Applications
	TITLE:=LuCI support for KMS Server (vlmcsd)
	URL:=https://github.com/Wind4/vlmcsd
	DEPENDS:=+libc
endef

define Package/luci-app-kms/description
	OpenWrt LuCI KMS activation server powered by Wind4/vlmcsd with
	DNS SRV auto-discovery, live client tracking, GVLK key directory,
	and real vlmcs KMS protocol diagnostics.
endef

define Package/luci-app-kms/conffiles
/etc/config/kms
/etc/vlmcsd.ini
endef

define Build/Prepare
	mkdir -p $(PKG_BUILD_DIR)/vlmcsd
	$(CP) ./vlmcsd/* $(PKG_BUILD_DIR)/vlmcsd/
endef

define Build/Compile
	$(MAKE) -C $(PKG_BUILD_DIR)/vlmcsd \
		CC="$(TARGET_CC)" \
		AR="$(TARGET_AR)" \
		THREADS=1 \
		DNS_PARSER=internal \
		SAFE_MODE=1 \
		FEATURES=full \
		STRIP=0 \
		VERBOSE=1 \
		VLMCSD_VERSION="svn1113" \
		all
endef

define Package/luci-app-kms/install
	$(INSTALL_DIR) $(1)/usr/bin
	$(INSTALL_BIN) $(PKG_BUILD_DIR)/vlmcsd/bin/vlmcsd $(1)/usr/bin/vlmcsd
	$(INSTALL_BIN) $(PKG_BUILD_DIR)/vlmcsd/bin/vlmcs $(1)/usr/bin/vlmcs

	$(INSTALL_DIR) $(1)/etc
	$(INSTALL_CONF) $(PKG_BUILD_DIR)/vlmcsd/etc/vlmcsd.ini $(1)/etc/vlmcsd.ini
	$(INSTALL_DATA) $(PKG_BUILD_DIR)/vlmcsd/etc/vlmcsd.kmd $(1)/etc/vlmcsd.kmd

	$(INSTALL_DIR) $(1)/usr/lib/lua/luci/controller
	$(INSTALL_DATA) ./luasrc/controller/kms.lua $(1)/usr/lib/lua/luci/controller/kms.lua

	$(INSTALL_DIR) $(1)/usr/lib/lua/luci/model/cbi
	$(INSTALL_DATA) ./luasrc/model/cbi/kms.lua $(1)/usr/lib/lua/luci/model/cbi/kms.lua

	$(INSTALL_DIR) $(1)/usr/lib/lua/luci/view/kms
	$(INSTALL_DATA) ./luasrc/view/kms/*.htm $(1)/usr/lib/lua/luci/view/kms/

	$(INSTALL_DIR) $(1)/etc/config
	$(INSTALL_CONF) ./root/etc/config/kms $(1)/etc/config/kms

	$(INSTALL_DIR) $(1)/etc/init.d
	$(INSTALL_BIN) ./root/etc/init.d/kms $(1)/etc/init.d/kms

	$(INSTALL_DIR) $(1)/etc/uci-defaults
	$(INSTALL_BIN) ./root/etc/uci-defaults/40_luci-kms $(1)/etc/uci-defaults/40_luci-kms
endef

define Package/luci-app-kms/postinst
#!/bin/sh
[ -n "$${IPKG_INSTROOT}" ] && exit 0
rm -f /tmp/luci-indexcache* 2>/dev/null || true
rm -rf /tmp/luci-modulecache/* 2>/dev/null || true
killall -HUP rpcd 2>/dev/null || true
if [ -x /etc/uci-defaults/40_luci-kms ]; then
	( . /etc/uci-defaults/40_luci-kms ) && rm -f /etc/uci-defaults/40_luci-kms
fi
chmod 0755 /etc/init.d/kms 2>/dev/null || true
if [ "$$(uci -q get kms.main.enabled || echo 1)" = "1" ]; then
	/etc/init.d/kms enable 2>/dev/null || true
	/etc/init.d/kms restart 2>/dev/null || true
fi
exit 0
endef

define Package/luci-app-kms/prerm
#!/bin/sh
[ -n "$${IPKG_INSTROOT}" ] && exit 0
/etc/init.d/kms stop 2>/dev/null || true
/etc/init.d/kms disable 2>/dev/null || true
exit 0
endef

$(eval $(call BuildPackage,luci-app-kms))
