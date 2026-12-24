include $(THEOS)/makefiles/common.mk

TOOL_NAME = wifitether16d
wifitether16d_ARCHS = arm64
wifitether16d_FILES = main.m WTUSBSharing.m WTUSBTrust.m WTTrustAccess.m WTDirectUSB.m WTLeaseDelivery.c
wifitether16d_CFLAGS = -fobjc-arc -Wall -Wextra -Werror
wifitether16d_FRAMEWORKS = Foundation CoreFoundation IOKit Security
wifitether16d_LIBRARIES = resolv
wifitether16d_WEAK_LIBRARIES = lockdown
wifitether16d_WEAK_FRAMEWORKS = PacketFilter
wifitether16d_CODESIGN_FLAGS = -Sentitlements.plist
wifitether16d_INSTALL_PATH = /usr/libexec

include $(THEOS_MAKE_PATH)/tool.mk
