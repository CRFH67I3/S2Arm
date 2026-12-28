// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
// 子组内联（nvn_vk_sg_inline.h）执行等价：同一输入下，改写前 / 改写后的计算模块在真实驱动（lavapipe）上各派发一次，
// 存储缓冲逐字节相同。只调用 Vulkan，不链后端。
// 用法：t_sg_inline_exec <目录> <对照名> <名>...：每个名读 <目录>/<名>.spv 与 <目录>/<名>.out.spv；
//   对照名是负对照：<目录>/<对照名>.spv 与第一个名的 .spv 比，必须不同（证明比较器能看出差别）。
// 每个模块：binding 0 一个存储缓冲（1024 个 32 位字），派发 1 个工作组。输出一行一个名，末行 sg-inline-exec failures=N。
#include <vulkan/vulkan.h>
#include "vk_die.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#define REQUIRE(x) do { if (!(x)) { fprintf(stderr, "sg-inline-exec assertion line %d: %s\n", __LINE__, #x); s2a_vk_die(2); } } while (0)
#define VK(x) REQUIRE((x) == VK_SUCCESS)
enum { WORDS = 1024 };

static VkDevice dev;
static VkQueue queue;
static VkPhysicalDeviceMemoryProperties memp;
static VkDescriptorSetLayout dsl;
static VkPipelineLayout pl;
static VkCommandPool pool;
static unsigned errors;

static VKAPI_ATTR VkBool32 VKAPI_CALL report(VkDebugUtilsMessageSeverityFlagBitsEXT sev, VkDebugUtilsMessageTypeFlagsEXT type,
                                             const VkDebugUtilsMessengerCallbackDataEXT *d, void *user) {
    (void)type; (void)user;
    if (sev & VK_DEBUG_UTILS_MESSAGE_SEVERITY_ERROR_BIT_EXT) { errors++; fprintf(stderr, "Validation Error %s\n", d->pMessage); }
    return VK_FALSE;
}

static uint32_t *load(const char *dir, const char *name, const char *suffix, size_t *bytes) {
    char path[1024]; REQUIRE(snprintf(path, sizeof path, "%s/%s%s", dir, name, suffix) < (int)sizeof path);
    FILE *f = fopen(path, "rb"); if (!f) { fprintf(stderr, "缺文件 %s\n", path); s2a_vk_die(2); }
    REQUIRE(!fseek(f, 0, SEEK_END)); long n = ftell(f); REQUIRE(n > 0 && !(n & 3)); rewind(f);
    uint32_t *w = malloc((size_t)n); REQUIRE(w); REQUIRE(fread(w, 1, (size_t)n, f) == (size_t)n); fclose(f);
    *bytes = (size_t)n; return w;
}

// Run one module over the fixed input; out gets the buffer after the dispatch.
static void run(const uint32_t *code, size_t bytes, uint32_t *out) {
    VkShaderModuleCreateInfo mci = {.sType = VK_STRUCTURE_TYPE_SHADER_MODULE_CREATE_INFO, .codeSize = bytes, .pCode = code};
    VkShaderModule mod; VK(vkCreateShaderModule(dev, &mci, NULL, &mod));
    VkComputePipelineCreateInfo cci = {.sType = VK_STRUCTURE_TYPE_COMPUTE_PIPELINE_CREATE_INFO, .layout = pl,
        .stage = {.sType = VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO, .stage = VK_SHADER_STAGE_COMPUTE_BIT, .module = mod, .pName = "main"}};
    VkPipeline pipe; VK(vkCreateComputePipelines(dev, VK_NULL_HANDLE, 1, &cci, NULL, &pipe));
    VkBufferCreateInfo bci = {.sType = VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO, .size = WORDS * 4, .usage = VK_BUFFER_USAGE_STORAGE_BUFFER_BIT};
    VkBuffer buf; VK(vkCreateBuffer(dev, &bci, NULL, &buf));
    VkMemoryRequirements mr; vkGetBufferMemoryRequirements(dev, buf, &mr);
    uint32_t type = UINT32_MAX;
    const VkMemoryPropertyFlags want = VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | VK_MEMORY_PROPERTY_HOST_COHERENT_BIT;
    for (uint32_t i = 0; i < memp.memoryTypeCount; i++)
        if ((mr.memoryTypeBits >> i & 1) && (memp.memoryTypes[i].propertyFlags & want) == want) { type = i; break; }
    REQUIRE(type != UINT32_MAX);
    VkMemoryAllocateInfo mai = {.sType = VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO, .allocationSize = mr.size, .memoryTypeIndex = type};
    VkDeviceMemory mem; VK(vkAllocateMemory(dev, &mai, NULL, &mem)); VK(vkBindBufferMemory(dev, buf, mem, 0));
    uint32_t *map; VK(vkMapMemory(dev, mem, 0, WORDS * 4, 0, (void **)&map));
    // Input: floats -3 .. 3 (sign changes drive the helpers' branches), the same bits read as uint by uint shaders.
    for (uint32_t i = 0; i < WORDS; i++) { const float x = (float)((int)(i * 7u % 13u) - 6) * 0.5f; memcpy(&map[i], &x, 4); }
    VkDescriptorPoolSize ps = {VK_DESCRIPTOR_TYPE_STORAGE_BUFFER, 1};
    VkDescriptorPoolCreateInfo dpci = {.sType = VK_STRUCTURE_TYPE_DESCRIPTOR_POOL_CREATE_INFO, .maxSets = 1, .poolSizeCount = 1, .pPoolSizes = &ps};
    VkDescriptorPool dp; VK(vkCreateDescriptorPool(dev, &dpci, NULL, &dp));
    VkDescriptorSetAllocateInfo dai = {.sType = VK_STRUCTURE_TYPE_DESCRIPTOR_SET_ALLOCATE_INFO, .descriptorPool = dp, .descriptorSetCount = 1, .pSetLayouts = &dsl};
    VkDescriptorSet set; VK(vkAllocateDescriptorSets(dev, &dai, &set));
    VkDescriptorBufferInfo dbi = {buf, 0, VK_WHOLE_SIZE};
    VkWriteDescriptorSet wr = {.sType = VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET, .dstSet = set, .descriptorCount = 1,
                               .descriptorType = VK_DESCRIPTOR_TYPE_STORAGE_BUFFER, .pBufferInfo = &dbi};
    vkUpdateDescriptorSets(dev, 1, &wr, 0, NULL);
    VkCommandBufferAllocateInfo cai = {.sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO, .commandPool = pool, .level = VK_COMMAND_BUFFER_LEVEL_PRIMARY, .commandBufferCount = 1};
    VkCommandBuffer cb; VK(vkAllocateCommandBuffers(dev, &cai, &cb));
    VkCommandBufferBeginInfo cbi = {.sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO, .flags = VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT};
    VK(vkBeginCommandBuffer(cb, &cbi));
    vkCmdBindPipeline(cb, VK_PIPELINE_BIND_POINT_COMPUTE, pipe);
    vkCmdBindDescriptorSets(cb, VK_PIPELINE_BIND_POINT_COMPUTE, pl, 0, 1, &set, 0, NULL);
    vkCmdDispatch(cb, 1, 1, 1);
    VkMemoryBarrier mb = {.sType = VK_STRUCTURE_TYPE_MEMORY_BARRIER, .srcAccessMask = VK_ACCESS_SHADER_WRITE_BIT, .dstAccessMask = VK_ACCESS_HOST_READ_BIT};
    vkCmdPipelineBarrier(cb, VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT, VK_PIPELINE_STAGE_HOST_BIT, 0, 1, &mb, 0, NULL, 0, NULL);
    VK(vkEndCommandBuffer(cb));
    VkFenceCreateInfo fci = {.sType = VK_STRUCTURE_TYPE_FENCE_CREATE_INFO};
    VkFence fence; VK(vkCreateFence(dev, &fci, NULL, &fence));
    VkSubmitInfo si = {.sType = VK_STRUCTURE_TYPE_SUBMIT_INFO, .commandBufferCount = 1, .pCommandBuffers = &cb};
    VK(vkQueueSubmit(queue, 1, &si, fence));
    VK(vkWaitForFences(dev, 1, &fence, VK_TRUE, S2A_TEST_FENCE_NS));
    memcpy(out, map, WORDS * 4);
    vkDestroyFence(dev, fence, NULL);
    vkFreeCommandBuffers(dev, pool, 1, &cb);
    vkDestroyDescriptorPool(dev, dp, NULL);
    vkUnmapMemory(dev, mem); vkDestroyBuffer(dev, buf, NULL); vkFreeMemory(dev, mem, NULL);
    vkDestroyPipeline(dev, pipe, NULL); vkDestroyShaderModule(dev, mod, NULL);
}

int main(int argc, char **argv) {
    REQUIRE(argc >= 4);
    const char *dir = argv[1];
    const char *ext[] = {VK_EXT_DEBUG_UTILS_EXTENSION_NAME};
    VkApplicationInfo app = {.sType = VK_STRUCTURE_TYPE_APPLICATION_INFO, .pApplicationName = "sg-inline-exec", .apiVersion = VK_API_VERSION_1_1};
    VkInstanceCreateInfo ici = {.sType = VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO, .pApplicationInfo = &app, .enabledExtensionCount = 1, .ppEnabledExtensionNames = ext};
    VkInstance inst; VK(vkCreateInstance(&ici, NULL, &inst));
    PFN_vkCreateDebugUtilsMessengerEXT mk = (PFN_vkCreateDebugUtilsMessengerEXT)vkGetInstanceProcAddr(inst, "vkCreateDebugUtilsMessengerEXT");
    REQUIRE(mk);
    VkDebugUtilsMessengerCreateInfoEXT dci = {.sType = VK_STRUCTURE_TYPE_DEBUG_UTILS_MESSENGER_CREATE_INFO_EXT,
        .messageSeverity = VK_DEBUG_UTILS_MESSAGE_SEVERITY_ERROR_BIT_EXT | VK_DEBUG_UTILS_MESSAGE_SEVERITY_WARNING_BIT_EXT,
        .messageType = VK_DEBUG_UTILS_MESSAGE_TYPE_GENERAL_BIT_EXT | VK_DEBUG_UTILS_MESSAGE_TYPE_VALIDATION_BIT_EXT, .pfnUserCallback = report};
    VkDebugUtilsMessengerEXT msg; VK(mk(inst, &dci, NULL, &msg));
    uint32_t n = 1; VkPhysicalDevice pd;
    VkResult er = vkEnumeratePhysicalDevices(inst, &n, &pd); REQUIRE((er == VK_SUCCESS || er == VK_INCOMPLETE) && n == 1);
    VkPhysicalDeviceSubgroupProperties sp = {.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_SUBGROUP_PROPERTIES};
    VkPhysicalDeviceProperties2 pp = {.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PROPERTIES_2, .pNext = &sp};
    vkGetPhysicalDeviceProperties2(pd, &pp);
    const VkSubgroupFeatureFlags need = VK_SUBGROUP_FEATURE_BASIC_BIT | VK_SUBGROUP_FEATURE_VOTE_BIT | VK_SUBGROUP_FEATURE_BALLOT_BIT | VK_SUBGROUP_FEATURE_SHUFFLE_BIT;
    REQUIRE((sp.supportedOperations & need) == need && (sp.supportedStages & VK_SHADER_STAGE_COMPUTE_BIT));
    printf("sg-inline-exec device=%s subgroup=%u\n", pp.properties.deviceName, sp.subgroupSize);
    vkGetPhysicalDeviceMemoryProperties(pd, &memp);
    float prio = 1.0f;
    VkDeviceQueueCreateInfo qci = {.sType = VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO, .queueFamilyIndex = 0, .queueCount = 1, .pQueuePriorities = &prio};
    VkDeviceCreateInfo dvci = {.sType = VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO, .queueCreateInfoCount = 1, .pQueueCreateInfos = &qci};
    VK(vkCreateDevice(pd, &dvci, NULL, &dev));
    vkGetDeviceQueue(dev, 0, 0, &queue);
    VkDescriptorSetLayoutBinding b = {0, VK_DESCRIPTOR_TYPE_STORAGE_BUFFER, 1, VK_SHADER_STAGE_COMPUTE_BIT, NULL};
    VkDescriptorSetLayoutCreateInfo lci = {.sType = VK_STRUCTURE_TYPE_DESCRIPTOR_SET_LAYOUT_CREATE_INFO, .bindingCount = 1, .pBindings = &b};
    VK(vkCreateDescriptorSetLayout(dev, &lci, NULL, &dsl));
    VkPipelineLayoutCreateInfo plci = {.sType = VK_STRUCTURE_TYPE_PIPELINE_LAYOUT_CREATE_INFO, .setLayoutCount = 1, .pSetLayouts = &dsl};
    VK(vkCreatePipelineLayout(dev, &plci, NULL, &pl));
    VkCommandPoolCreateInfo cpci = {.sType = VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO, .queueFamilyIndex = 0};
    VK(vkCreateCommandPool(dev, &cpci, NULL, &pool));

    static uint32_t a[WORDS], b2[WORDS], in[WORDS], first[WORDS];
    for (uint32_t i = 0; i < WORDS; i++) { const float x = (float)((int)(i * 7u % 13u) - 6) * 0.5f; memcpy(&in[i], &x, 4); }
    unsigned failures = 0;
    for (int k = 3; k < argc; k++) {
        size_t n0, n1;
        uint32_t *orig = load(dir, argv[k], ".spv", &n0), *inl = load(dir, argv[k], ".out.spv", &n1);
        run(orig, n0, a); run(inl, n1, b2);
        unsigned diff = 0, wrote = 0;
        for (uint32_t i = 0; i < WORDS; i++) { diff += a[i] != b2[i]; wrote += a[i] != in[i]; }
        const int ok = diff == 0 && wrote > 0;
        failures += !ok;
        printf("sg-inline-exec %s 不同字=%u 写过字=%u %s\n", argv[k], diff, wrote, ok ? "通" : "EXPECT 改写前后相同且写过");
        if (k == 3) memcpy(first, a, sizeof a);
        free(orig); free(inl);
    }
    {   // negative control: another module on the same input must give a different buffer
        size_t nn; uint32_t *neg = load(dir, argv[2], ".spv", &nn);
        run(neg, nn, a); free(neg);
        unsigned diff = 0;
        for (uint32_t i = 0; i < WORDS; i++) diff += a[i] != first[i];
        failures += diff == 0;
        printf("sg-inline-exec 负对照 %s vs %s 不同字=%u %s\n", argv[2], argv[3], diff, diff ? "通" : "EXPECT 比较器看出差别");
    }
    vkDestroyCommandPool(dev, pool, NULL); vkDestroyPipelineLayout(dev, pl, NULL); vkDestroyDescriptorSetLayout(dev, dsl, NULL);
    vkDestroyDevice(dev, NULL);
    PFN_vkDestroyDebugUtilsMessengerEXT rm = (PFN_vkDestroyDebugUtilsMessengerEXT)vkGetInstanceProcAddr(inst, "vkDestroyDebugUtilsMessengerEXT");
    if (rm) rm(inst, msg, NULL);
    vkDestroyInstance(inst, NULL);
    failures += errors;
    printf("sg-inline-exec failures=%u validation_errors=%u\n", failures, errors);
    return failures ? 1 : 0;
}
