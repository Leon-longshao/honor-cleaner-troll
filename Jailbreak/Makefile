#
#  HonorCleaner (Jailbreak / root edition) — theos Makefile
#
#  编译环境：macOS + Theos (https://github.com/theos/theos) + Xcode 命令行工具
#  目标设备：越狱 iOS 15+（rootful 或 rootless）
#
#  安装与使用：
#    make package install
#    ssh root@<iPhone-IP>
#    /var/jb/usr/bin/HonorCleaner   # rootless 下二进制路径；rootful 为 /usr/bin/HonorCleaner
#  或把 .app 拖入 /var/jb/Applications/ 后执行：
#    sudo /var/jb/Applications/HonorCleaner.app/HonorCleaner
#

TARGET_NAME = HonorCleaner
HonorCleaner_FILES = $(wildcard *.swift) $(wildcard ../Shared/*.swift)
HonorCleaner_FRAMEWORKS = UIKit SwiftUI CryptoKit
HonorCleaner_CODESIGN_FLAGS = -S$(CURDIR)/entitlements.plist
HonorCleaner_INSTALL_PATH = /var/jb/Applications

# 越狱签名使用 ldid（platform-application / no-container 无法通过普通 codesign 签发）
CODESIGN = ldid

include $(THEOS)/makefiles/common.mk
include $(THEOS_MAKE_PATH)/application.mk
