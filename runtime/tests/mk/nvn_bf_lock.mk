# native-test-nvn_bf_lock：本单测的构建规则（runtime/build.mk 末尾按 runtime/tests/mk/*.mk 收进来；新单测只新增一个分片，不改 build.mk）
NATIVE_TEST_OWN += nvn_bf_lock
ifeq ($(S2A_UNAME),Darwin)
# 可读瓦片版特化（bf_fn）锁只护表与在途：一个键特化卡住时别的键、已有的键不等，同键只等那一个（D-MRKW）
NVN_BF_LOCK_HOST_OBJS = $(filter-out %/loadprog.c.o,$(NVN_TEST_HOST_OBJS))   # 同 nvn_warmtick：前端换替身
$(BUILD)/tests/t_nvn_bf_lock: graphics/nvn/tests/t_nvn_bf_lock.m $(NVN_MTL_DEPS) $(NVN_BF_LOCK_HOST_OBJS) $(NVN_TEST_LIB) $(NVN_TEST_WIDEN)
	$(CC) $(CFLAGS) -std=gnu11 -fobjc-arc -Wno-unused-function -Wno-unguarded-availability-new -Wno-unguarded-availability \
	  $(NATIVE_INC) -Igraphics/nvn/host -Igraphics/nvn/gfx/nvn -Igraphics/nvn/gfx/nvn/include -Igraphics/nvn/third_party/vulkan-headers/include \
	  -o $@ graphics/nvn/tests/t_nvn_bf_lock.m graphics/nvn/tests/warmtick_front_stub.c $(NVN_BF_LOCK_HOST_OBJS) $(NVN_TEST_LIB) $(NVN_TEST_WIDEN) \
	  -Wl,-rpath,@executable_path/nvn/widen $(NVN_TEST_WEAK) \
	  -framework Metal -framework Foundation -framework QuartzCore -framework CoreGraphics \
	  -framework ImageIO -framework UniformTypeIdentifiers -lc++
.PHONY: native-test-nvn_bf_lock
native-test-nvn_bf_lock: $(BUILD)/tests/t_nvn_bf_lock
	$(BUILD)/tests/t_nvn_bf_lock
TEST_TARGETS += native-test-nvn_bf_lock
endif
