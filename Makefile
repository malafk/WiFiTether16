THEOS_PACKAGE_SCHEME = rootless
TARGET = iphone:clang:16.5:16.0

include $(THEOS)/makefiles/common.mk

SUBPROJECTS += WiFiTetherDaemon
SUBPROJECTS += WiFiTetherPrefs

include $(THEOS_MAKE_PATH)/aggregate.mk
