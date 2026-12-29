# native-test-nvn_px_store：本单测的构建规则（runtime/build.mk 末尾按 runtime/tests/mk/*.mk 收进来；新单测只新增一个分片，不改 build.mk）
NATIVE_TEST_OWN += nvn_px_store
ifeq ($(S2A_UNAME),Darwin)
# 像素存储上限：投机建前估颜色目标每像素片上存储，可能超上限不建（D-R6AZ）
$(BUILD)/tests/t_nvn_px_store: graphics/nvn/tests/t_nvn_px_store.m graphics/nvn/gfx/nvn/nvn_mtl.m $(NVN_TEST_HOST_OBJS) $(NVN_MTL_VIEW_LIB) $(NVN_TEST_LIB) $(NVN_TEST_WIDEN)
	$(CC) $(CFLAGS) -std=gnu11 -fobjc-arc -Wno-unused-function -Wno-unguarded-availability-new -Wno-unguarded-availability \
	  $(NATIVE_INC) -Igraphics/nvn/host -Igraphics/nvn/gfx/nvn -Igraphics/nvn/gfx/nvn/include -Igraphics/nvn/third_party/vulkan-headers/include \
	  -o $@ graphics/nvn/tests/t_nvn_px_store.m $(NVN_TEST_HOST_OBJS) $(NVN_MTL_VIEW_LIB) $(NVN_TEST_LIB) $(NVN_TEST_WIDEN) \
	  -Wl,-rpath,@executable_path/nvn/widen $(NVN_TEST_WEAK) \
	  -framework Metal -framework Foundation -framework QuartzCore -framework CoreGraphics \
	  -framework ImageIO -framework UniformTypeIdentifiers -lc++
.PHONY: native-test-nvn_px_store
native-test-nvn_px_store: $(BUILD)/tests/t_nvn_px_store
	NXGAL_BE=mtl4 $(BUILD)/tests/t_nvn_px_store
	NXGAL_BE=mtl3 $(BUILD)/tests/t_nvn_px_store
TEST_TARGETS += native-test-nvn_px_store
endif
