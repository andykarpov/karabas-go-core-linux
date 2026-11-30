################################################################################
#
# kgnet
#
################################################################################

KGNET_VERSION = 1.0
KGNET_SITE = $(BR2_EXTERNAL_KARABAS_PATH)/package/kgnet/src
KGNET_SITE_METHOD = local
KGNET_LICENSE = GPL-3.0+
# the licence text of the repo (LICENSE at its root), copied in after the rsync of the local source
KGNET_LICENSE_FILES = COPYING

define KGNET_COPY_LICENSE
	cp $(BR2_EXTERNAL_KARABAS_PATH)/../../../LICENSE $(@D)/COPYING
endef
KGNET_POST_RSYNC_HOOKS += KGNET_COPY_LICENSE

define KGNET_BUILD_CMDS
	$(TARGET_CC) $(TARGET_CFLAGS) $(TARGET_LDFLAGS) -Wall -o $(@D)/kgnet $(@D)/kgnet.c
endef

define KGNET_INSTALL_TARGET_CMDS
	$(INSTALL) -D -m 0755 $(@D)/kgnet $(TARGET_DIR)/usr/sbin/kgnet
	$(INSTALL) -D -m 0644 $(BR2_EXTERNAL_KARABAS_PATH)/package/kgnet/files/hev-socks5-tunnel.yml \
		$(TARGET_DIR)/etc/hev-socks5-tunnel.yml
endef

define KGNET_INSTALL_INIT_SYSV
	$(INSTALL) -D -m 0755 $(BR2_EXTERNAL_KARABAS_PATH)/package/kgnet/files/S45kgnet \
		$(TARGET_DIR)/etc/init.d/S45kgnet
endef

$(eval $(generic-package))
