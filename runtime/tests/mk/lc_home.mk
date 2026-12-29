# native-test-lc_home：本单测的构建规则（runtime/build.mk 末尾按 runtime/tests/mk/*.mk 收进来）
NATIVE_TEST_OWN += lc_home
.PHONY: native-test-lc_home
native-test-lc_home:
	@mkdir -p $(BUILD)/tests
	$(CC) $(CFLAGS) -o $(BUILD)/tests/t_lc_home runtime/tests/t_lc_home.c
	$(BUILD)/tests/t_lc_home
TEST_TARGETS += native-test-lc_home
