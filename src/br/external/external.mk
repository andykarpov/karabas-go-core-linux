include $(sort $(wildcard $(BR2_EXTERNAL_KARABAS_PATH)/package/*/*.mk))

# Ф7: buildroot gives libcurl a CA bundle with openssl / wolfssl only; with mbedTLS curl is built with none
# (CURL_CA_BUNDLE '') and fails every https:// as "not correctly signed by the trusted CA". This file is
# included after package/*/*.mk, the configure options are expanded at the build.
ifeq ($(BR2_PACKAGE_LIBCURL_MBEDTLS),y)
LIBCURL_CONF_OPTS += --with-ca-bundle=/etc/ssl/certs/ca-certificates.crt
endif
