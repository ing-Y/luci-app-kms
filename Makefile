include $(TOPDIR)/rules.mk

PKG_NAME:=luci-app-kms
PKG_VERSION:=1.0.6

PKG_LICENSE:=MIT
PKG_MAINTAINER:=ing-Y

PKG_BUILD_DIR:=$(BUILD_DIR)/$(PKG_NAME)-$(PKG_VERSION)
PKG_BUILD_PARALLEL:=1

include $(INCLUDE_DIR)/package.mk

ifeq ($(UNIVERSAL),1)
RSTRIP:=true
define Package/luci-app-kms
	SECTION:=luci
	CATEGORY:=LuCI
	SUBMENU:=3. Applications
	TITLE:=LuCI support for KMS Server (vlmcsd)
	URL:=https://github.com/Wind4/vlmcsd
	PKGARCH:=all
endef
else
define Package/luci-app-kms
	SECTION:=luci
	CATEGORY:=LuCI
	SUBMENU:=3. Applications
	TITLE:=LuCI support for KMS Server (vlmcsd)
	URL:=https://github.com/Wind4/vlmcsd
	DEPENDS:=+libc
endef
endif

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

ifeq ($(UNIVERSAL),1)
define Build/Compile
	true
endef
else
define Build/Compile
	$(MAKE) -C $(PKG_BUILD_DIR)/vlmcsd \
		CC="$(TARGET_CC)" \
		AR="$(TARGET_AR)" \
		LDFLAGS="-static" \
		THREADS=1 \
		DNS_PARSER=internal \
		SAFE_MODE=1 \
		FEATURES=full \
		STRIP=0 \
		VERBOSE=1 \
		VLMCSD_VERSION="svn1113" \
		all
endef
endif

ifeq ($(UNIVERSAL),1)
define KMS_INSTALL_BINS
	$(INSTALL_DIR) $(1)/usr/libexec/kms
	for arch in x86_64 i386 aarch64 armv7 mipsel mips; do \
		if [ -d "./prebuilt/$$$$arch" ]; then \
			$(INSTALL_DIR) "$(1)/usr/libexec/kms/$$$$arch"; \
			$(INSTALL_BIN) "./prebuilt/$$$$arch/vlmcsd" "$(1)/usr/libexec/kms/$$$$arch/vlmcsd"; \
			$(INSTALL_BIN) "./prebuilt/$$$$arch/vlmcs" "$(1)/usr/libexec/kms/$$$$arch/vlmcs"; \
		fi; \
	done
endef
else
define KMS_INSTALL_BINS
	$(INSTALL_DIR) $(1)/usr/bin
	$(INSTALL_BIN) $(PKG_BUILD_DIR)/vlmcsd/bin/vlmcsd $(1)/usr/bin/vlmcsd
	$(INSTALL_BIN) $(PKG_BUILD_DIR)/vlmcsd/bin/vlmcs $(1)/usr/bin/vlmcs
endef
endif

define Package/luci-app-kms/install
	$(call KMS_INSTALL_BINS,$(1))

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

if [ -d /usr/libexec/kms ]; then
	ARCH_U="$$(uname -m 2>/dev/null)"
	REL_ARCH="$$(cat /etc/openwrt_release /etc/os-release 2>/dev/null | grep -iE 'DISTRIB_ARCH|OPENWRT_ARCH' | head -n 1)"
	CANDS=""
	case "$$ARCH_U" in
		aarch64*|arm64*) CANDS="aarch64 armv7" ;;
		x86_64*|amd64*) CANDS="x86_64 i386" ;;
		i?86*|x86*) CANDS="i386" ;;
		arm*) CANDS="armv7 aarch64" ;;
		mips*)
			case "$$REL_ARCH" in
				*mipsel*) CANDS="mipsel mips" ;;
				*)
					ENDIAN=""
					if command -v hexdump >/dev/null 2>&1 && [ -r /bin/sh ]; then
						ENDIAN="$$(hexdump -n 1 -s 5 -e '1/1 "%02x"' /bin/sh 2>/dev/null)"
					fi
					if [ "$$ENDIAN" = "01" ]; then
						CANDS="mipsel mips"
					else
						CANDS="mips mipsel"
					fi
					;;
			esac
			;;
	esac
	CANDS="$$CANDS aarch64 x86_64 armv7 mipsel mips i386"
	PICKED=""
	for c in $$CANDS; do
		if [ -x "/usr/libexec/kms/$$c/vlmcsd" ] && "/usr/libexec/kms/$$c/vlmcsd" -V >/dev/null 2>&1; then
			PICKED="$$c"
			break
		fi
	done
	if [ -n "$$PICKED" ]; then
		mkdir -p /usr/bin
		cp -f "/usr/libexec/kms/$$PICKED/vlmcsd" /usr/bin/vlmcsd
		cp -f "/usr/libexec/kms/$$PICKED/vlmcs" /usr/bin/vlmcs
		chmod 0755 /usr/bin/vlmcsd /usr/bin/vlmcs
		rm -rf /usr/libexec/kms
	else
		echo "Warning: No compatible vlmcsd binary matched $$ARCH_U" >&2
	fi
fi

rm -f /tmp/luci-indexcache* 2>/dev/null || true
rm -rf /tmp/luci-modulecache/* 2>/dev/null || true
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
if [ "$$1" != "upgrade" ]; then
	/etc/init.d/kms disable 2>/dev/null || true
	if [ ! -f /usr/lib/opkg/info/vlmcsd.list ]; then
		rm -f /usr/bin/vlmcsd /usr/bin/vlmcs 2>/dev/null || true
	fi
fi
exit 0
endef

$(eval $(call BuildPackage,luci-app-kms))
