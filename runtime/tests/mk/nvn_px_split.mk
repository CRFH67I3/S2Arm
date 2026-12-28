# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 S2Arm contributors

# native-test-nvn_px_split：颜色目标超像素存储上限拆两遍（D-R6AZ 第二步；受限档 / 不受限档 × Metal 3 / Metal 4）
NATIVE_TEST_OWN += nvn_px_split
ifeq ($(S2A_UNAME),Darwin)
$(BUILD)/tests/t_nvn_px_split: graphics/nvn/tests/t_nvn_px_split.m $(NVN_MTL_DEPS) graphics/nvn/gfx/nvn/nvn_protos.h graphics/nvn/gfx/nvn/include/nvn.h $(NVN_TEST_HOST_OBJS) $(NVN_MTL_VIEW_LIB) $(NVN_TEST_LIB) $(NVN_TEST_WIDEN)
	$(CC) $(CFLAGS) -std=gnu11 -fobjc-arc -Wno-unused-function -Wno-unguarded-availability-new -Wno-unguarded-availability \
	  $(NATIVE_INC) -Igraphics/nvn/host -Igraphics/nvn/gfx/nvn -Igraphics/nvn/gfx/nvn/include -Igraphics/nvn/third_party/vulkan-headers/include \
	  -o $@ graphics/nvn/tests/t_nvn_px_split.m $(NVN_TEST_HOST_OBJS) $(NVN_MTL_VIEW_LIB) $(NVN_TEST_LIB) $(NVN_TEST_WIDEN) \
	  -Wl,-rpath,@executable_path/nvn/widen $(NVN_TEST_WEAK) \
	  -framework Metal -framework Foundation -framework QuartzCore -framework CoreGraphics \
	  -framework ImageIO -framework UniformTypeIdentifiers -lc++
.PHONY: native-test-nvn_px_split
native-test-nvn_px_split: $(BUILD)/tests/t_nvn_px_split
	timeout 120 $(BUILD)/tests/t_nvn_px_split
TEST_TARGETS += native-test-nvn_px_split
endif
