# native-test-wg_catch：帧间隔工作组系统调用外壳的 @try/@catch（ios/wg_objc.m，D-5EAP）——只用 Foundation，Mac 直接编。
#   不走 -fobjc-arc：os_workgroup 由外壳手动管理（Create 规则，进程生命周期持有），结果跨给纯 C 的 thread.c，不能让 ARC 在返回时释放。
NATIVE_TEST_OWN += wg_catch
.PHONY: native-test-wg_catch
native-test-wg_catch:
	@mkdir -p $(BUILD)/tests
	$(CC) $(CFLAGS) $(NATIVE_INC) -o $(BUILD)/tests/t_wg_catch runtime/tests/t_wg_catch.m ios/wg_objc.m -framework Foundation
	$(BUILD)/tests/t_wg_catch
TEST_TARGETS += native-test-wg_catch
