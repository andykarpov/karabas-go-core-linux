################################################################################
#
# hev-socks5-tunnel
#
################################################################################

HEV_SOCKS5_TUNNEL_VERSION = 2.20.0
HEV_SOCKS5_TUNNEL_SOURCE = hev-socks5-tunnel-$(HEV_SOCKS5_TUNNEL_VERSION).tar.xz
HEV_SOCKS5_TUNNEL_SITE = https://github.com/heiher/hev-socks5-tunnel/releases/download/$(HEV_SOCKS5_TUNNEL_VERSION)
HEV_SOCKS5_TUNNEL_LICENSE = MIT
HEV_SOCKS5_TUNNEL_LICENSE_FILES = LICENSE

define HEV_SOCKS5_TUNNEL_BUILD_CMDS
	$(TARGET_MAKE_ENV) $(MAKE) -C $(@D) CROSS_PREFIX="$(TARGET_CROSS)" CFLAGS="$(TARGET_CFLAGS)" exec
endef

define HEV_SOCKS5_TUNNEL_INSTALL_TARGET_CMDS
	$(INSTALL) -D -m 0755 $(@D)/bin/hev-socks5-tunnel $(TARGET_DIR)/usr/bin/hev-socks5-tunnel
endef

$(eval $(generic-package))
