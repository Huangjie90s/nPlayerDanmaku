export THEOS ?= /Users/jiehuang/theos

ARCHS = arm64
export DEBUG = 0
TARGET = iphone:clang:17.2:13.0

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = NPlayerDanmaku
NPlayerDanmaku_FILES = src/NPDanmakuSettings.m src/NPDanmakuOverlay.m src/NPDanmakuLoader.m src/NPDanmakuUI.m src/NPDanmakuHook.m
NPlayerDanmaku_CFLAGS = -fobjc-arc -Wno-deprecated-declarations -Wno-unused-function -Wno-unused-variable
NPlayerDanmaku_FRAMEWORKS = UIKit Foundation QuartzCore CoreGraphics

include $(THEOS_MAKE_PATH)/tweak.mk