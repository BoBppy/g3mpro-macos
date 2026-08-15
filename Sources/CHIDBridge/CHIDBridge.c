#include "CHIDBridge.h"

#include <hidapi/hidapi.h>
#include <hidapi/hidapi_darwin.h>
#include <IOKit/hidsystem/IOHIDLib.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#define G3M_VID 0x320F
#define G3M_PID 0x706E
#define G3M_REPORT_SIZE 64
#define G3M_DEFAULT_CHUNK 24

static hid_device *g_stage_monitor = NULL;
static int g_stage_monitor_slot = -1;
static int g_stage_monitor_f24_down = 0;
static uint8_t g_stage_original_mapping[510] = {0};
static size_t g_stage_mapping_length = 0;
static size_t g_stage_mapping_chunk = G3M_DEFAULT_CHUNK;

static void set_error(char *out, size_t capacity, const char *text) {
    if (!out || !capacity) return;
    snprintf(out, capacity, "%s", text ? text : "未知错误");
}

static void set_hid_error(char *out, size_t capacity, const char *prefix, hid_device *device) {
    const wchar_t *wide = hid_error(device);
    if (!out || !capacity) return;
    if (!wide) { snprintf(out, capacity, "%s", prefix); return; }
    char converted[320] = {0};
    wcstombs(converted, wide, sizeof(converted) - 1);
    snprintf(out, capacity, "%s：%s", prefix, converted[0] ? converted : "HID 错误");
}

static void prefix_error(char *out, size_t capacity, const char *step) {
    if (!out || !capacity || !step) return;
    char previous[384] = {0};
    snprintf(previous, sizeof(previous), "%s", out);
    snprintf(out, capacity, "%s：%s", step, previous[0] ? previous : "设备通信失败");
}

static hid_device *open_receiver(char *error_text, size_t error_capacity) {
    hid_darwin_set_open_exclusive(0);
    struct hid_device_info *all = hid_enumerate(G3M_VID, G3M_PID);
    char *fallback = NULL;
    char *preferred = NULL;
    for (const struct hid_device_info *p = all; p; p = p->next) {
        if (p->interface_number != 1) continue;
        if (!fallback && p->usage_page == 0x0001 && p->usage == 0x0006)
            fallback = strdup(p->path);
        if (p->usage_page == 0xFF1C && p->usage == 0x0092) {
            preferred = strdup(p->path);
            break;
        }
    }
    hid_free_enumeration(all);
    char *path = preferred ? preferred : fallback;
    if (!path) {
        free(fallback);
        set_error(error_text, error_capacity, "未找到 G3M Pro 2.4G 接收器的配置接口");
        return NULL;
    }
    if (preferred && fallback) free(fallback);
    hid_device *device = hid_open_path(path);
    free(path);
    if (!device) set_hid_error(error_text, error_capacity, "打开接收器失败", NULL);
    return device;
}

int g3m_receiver_present(void) {
    if (hid_init() != 0) return 0;
    struct hid_device_info *all = hid_enumerate(G3M_VID, G3M_PID);
    int present = all != NULL;
    hid_free_enumeration(all);
    return present;
}

int g3m_input_monitoring_status(void) {
    return (int)IOHIDCheckAccess(kIOHIDRequestTypeListenEvent);
}

int g3m_request_input_monitoring(void) {
    return IOHIDRequestAccess(kIOHIDRequestTypeListenEvent) ? 1 : 0;
}

static void build_packet(uint8_t packet[64], uint8_t command, uint8_t length,
                         uint16_t offset, const uint8_t *payload) {
    memset(packet, 0, G3M_REPORT_SIZE);
    packet[0] = 0x04;
    packet[3] = command;
    packet[4] = length;
    packet[5] = (uint8_t)offset;
    packet[6] = (uint8_t)(offset >> 8);
    if (payload && length) memcpy(packet + 8, payload, length);
    uint16_t checksum = 0;
    for (size_t i = 3; i < G3M_REPORT_SIZE; ++i) checksum = (uint16_t)(checksum + packet[i]);
    packet[1] = (uint8_t)checksum;
    packet[2] = (uint8_t)(checksum >> 8);
}

static int transact(hid_device *device, uint8_t command, uint8_t length,
                    uint16_t offset, const uint8_t *payload, uint8_t response[64],
                    int timeout_ms, char *error_text, size_t error_capacity) {
    uint8_t drain[128];
    while (hid_read_timeout(device, drain, sizeof(drain), 0) > 0) {}
    uint8_t packet[64];
    build_packet(packet, command, length, offset, payload);
    int written = hid_write(device, packet, sizeof(packet));
    if (written != G3M_REPORT_SIZE) {
        set_hid_error(error_text, error_capacity, "发送 HID 报告失败", device);
        return G3M_IO_FAILED;
    }
    int elapsed = 0;
    while (elapsed < timeout_ms) {
        uint8_t input[128] = {0};
        int slice = timeout_ms - elapsed < 100 ? timeout_ms - elapsed : 100;
        int count = hid_read_timeout(device, input, sizeof(input), slice);
        elapsed += slice;
        if (count < 0) {
            set_hid_error(error_text, error_capacity, "读取 HID 报告失败", device);
            return G3M_IO_FAILED;
        }
        if (!count) continue;
        if (count >= 4 && input[0] == 0x04 && input[3] == 0xFF) {
            set_error(error_text, error_capacity, "接收器拒绝了该命令");
            return G3M_DEVICE_REJECTED;
        }
        if (count >= G3M_REPORT_SIZE && input[0] == 0x04 && input[3] == command) {
            memcpy(response, input, G3M_REPORT_SIZE);
            if (input[7] == 0xFF || input[7] == 0xFE) {
                set_error(error_text, error_capacity, input[7] == 0xFF ? "设备返回命令错误" : "设备返回参数错误");
                return G3M_DEVICE_REJECTED;
            }
            return G3M_OK;
        }
    }
    set_error(error_text, error_capacity, "等待接收器响应超时");
    return G3M_TIMEOUT;
}

static int end_session(hid_device *device, uint8_t response[64],
                       char *error_text, size_t error_capacity) {
    // Protocol_EndSession in the original driver always leaves the device a
    // 10 ms commit window before command 0x02. This matters for both runtime
    // setters and writes to the live/profile configuration regions.
    usleep(10000);
    return transact(device, 0x02, 0, 0, NULL, response, 1200,
                    error_text, error_capacity);
}

static int ensure_online(hid_device *device, char *error_text, size_t error_capacity) {
    uint8_t response[64];
    for (int attempt = 0; attempt < 8; ++attempt) {
        int result = transact(device, 0xAA, 0, 0, NULL, response, 350, error_text, error_capacity);
        if (result == G3M_OK && response[8] == 0xFF) return G3M_OK;
        usleep(100000);
    }
    set_error(error_text, error_capacity, "接收器已连接，但鼠标未在线；移动鼠标后重试");
    return G3M_MOUSE_OFFLINE;
}

static int read_chunked(hid_device *device, uint8_t command, uint8_t *destination,
                        size_t length, uint16_t offset, size_t chunk,
                        char *error_text, size_t error_capacity) {
    uint8_t response[64];
    for (size_t copied = 0; copied < length;) {
        size_t amount = length - copied;
        if (amount > chunk) amount = chunk;
        int result = transact(device, command, (uint8_t)amount, (uint16_t)(offset + copied),
                              NULL, response, 1200, error_text, error_capacity);
        if (result != G3M_OK) return result;
        memcpy(destination + copied, response + 8, amount);
        copied += amount;
    }
    return G3M_OK;
}

static int write_chunked(hid_device *device, uint8_t command, const uint8_t *source,
                         size_t length, uint16_t offset, size_t chunk,
                         char *error_text, size_t error_capacity) {
    uint8_t response[64];
    for (size_t copied = 0; copied < length;) {
        size_t amount = length - copied;
        if (amount > chunk) amount = chunk;
        int result = transact(device, command, (uint8_t)amount, (uint16_t)(offset + copied),
                              source + copied, response, 1200, error_text, error_capacity);
        if (result != G3M_OK) {
            char step[96];
            snprintf(step, sizeof(step), "写入命令 0x%02X（偏移 %u）",
                     command, (unsigned)(offset + copied));
            prefix_error(error_text, error_capacity, step);
            return result;
        }
        copied += amount;
    }
    return G3M_OK;
}

static size_t chunk_from_header(const uint8_t header[34]) {
    uint8_t chunk = header[6];
    return chunk >= 1 && chunk <= 56 ? chunk : G3M_DEFAULT_CHUNK;
}

static int read_snapshot_open(hid_device *device, uint8_t profile84[84], uint8_t header34[34],
                              uint8_t *profile_index, uint8_t *battery_percent,
                              char *error_text, size_t error_capacity) {
    uint8_t response[64] = {0};
    int result = ensure_online(device, error_text, error_capacity);
    if (result != G3M_OK) return result;
    result = transact(device, 0x01, 0, 0, NULL, response, 1200, error_text, error_capacity);
    if (result != G3M_OK) return result;
    int final_result = G3M_OK;
    memset(header34, 0, 34);
    memset(profile84, 0, 84);
    final_result = read_chunked(device, 0x03, header34, 34, 0, G3M_DEFAULT_CHUNK,
                                error_text, error_capacity);
    size_t chunk = final_result == G3M_OK ? chunk_from_header(header34) : G3M_DEFAULT_CHUNK;
    if (final_result == G3M_OK) {
        final_result = transact(device, 0x1A, 6, 0, NULL, response, 1200, error_text, error_capacity);
        if (final_result == G3M_OK && battery_percent) *battery_percent = response[8] <= 100 ? response[8] : 0xFF;
    }
    if (final_result == G3M_OK) {
        final_result = read_chunked(device, 0x05, profile_index, 1, 0, chunk,
                                    error_text, error_capacity);
    }
    if (final_result == G3M_OK) {
        final_result = read_chunked(device, 0x05, profile84, 84,
                                    (uint16_t)(86u * *profile_index), chunk,
                                    error_text, error_capacity);
    }
    int end_result = end_session(device, response, error_text, error_capacity);
    return final_result != G3M_OK ? final_result : end_result;
}

int g3m_read_snapshot(uint8_t profile84[84], uint8_t header34[34],
                      uint8_t *profile_index, uint8_t *battery_percent,
                      char *error_text, size_t error_capacity) {
    if (!profile84 || !header34 || !profile_index || !battery_percent) return G3M_INVALID_ARGUMENT;
    if (hid_init() != 0) { set_error(error_text, error_capacity, "HIDAPI 初始化失败"); return G3M_IO_FAILED; }
    hid_device *device = open_receiver(error_text, error_capacity);
    if (!device) return g3m_receiver_present() ? G3M_OPEN_FAILED : G3M_RECEIVER_NOT_FOUND;
    *battery_percent = 0xFF;
    int result = read_snapshot_open(device, profile84, header34, profile_index,
                                    battery_percent, error_text, error_capacity);
    hid_close(device);
    return result;
}

static int set_runtime_value(uint8_t command, uint8_t value,
                             char *error_text, size_t error_capacity) {
    if (hid_init() != 0) return G3M_IO_FAILED;
    hid_device *device = open_receiver(error_text, error_capacity);
    if (!device) return g3m_receiver_present() ? G3M_OPEN_FAILED : G3M_RECEIVER_NOT_FOUND;
    int result = ensure_online(device, error_text, error_capacity);
    uint8_t response[64];
    if (result == G3M_OK) result = transact(device, 0x01, 0, 0, NULL, response, 1200, error_text, error_capacity);
    if (result == G3M_OK) result = transact(device, command, 1, 0, &value, response, 1200, error_text, error_capacity);
    if (result == G3M_OK) result = end_session(device, response, error_text, error_capacity);
    hid_close(device);
    return result;
}

int g3m_set_active_stage(uint8_t stage, char *error_text, size_t error_capacity) {
    if (stage >= 7) { set_error(error_text, error_capacity, "DPI 档位超出范围"); return G3M_INVALID_ARGUMENT; }
    return set_runtime_value(0x28, stage, error_text, error_capacity);
}

int g3m_set_polling_rate(uint8_t rate_index, char *error_text, size_t error_capacity) {
    if (rate_index >= 5) { set_error(error_text, error_capacity, "回报率档位超出范围"); return G3M_INVALID_ARGUMENT; }
    return set_runtime_value(0x29, rate_index, error_text, error_capacity);
}

int g3m_write_profile_verified(const uint8_t profile84[84], uint8_t profile_index,
                               uint8_t readback84[84],
                               char *error_text, size_t error_capacity) {
    if (!profile84 || !readback84) return G3M_INVALID_ARGUMENT;
    if (hid_init() != 0) return G3M_IO_FAILED;
    hid_device *device = open_receiver(error_text, error_capacity);
    if (!device) return g3m_receiver_present() ? G3M_OPEN_FAILED : G3M_RECEIVER_NOT_FOUND;
    uint8_t response[64], header[34] = {0};
    int result = ensure_online(device, error_text, error_capacity);
    if (result == G3M_OK) result = transact(device, 0x01, 0, 0, NULL, response, 1200, error_text, error_capacity);
    if (result == G3M_OK) result = read_chunked(device, 0x03, header, 34, 0, G3M_DEFAULT_CHUNK, error_text, error_capacity);
    size_t chunk = chunk_from_header(header);
    if (result == G3M_OK) result = write_chunked(device, 0x06, profile84, 84,
                                                 (uint16_t)(86u * profile_index), chunk,
                                                 error_text, error_capacity);
    if (result == G3M_OK) result = end_session(device, response, error_text, error_capacity);
    hid_close(device);
    if (result != G3M_OK) return result;

    uint8_t verify_header[34], verify_index = 0, battery = 0xFF;
    result = g3m_read_snapshot(readback84, verify_header, &verify_index, &battery,
                               error_text, error_capacity);
    if (result != G3M_OK) return result;
    if (verify_index != profile_index || memcmp(profile84, readback84, 84) != 0) {
        set_error(error_text, error_capacity, "设备写入后读回内容不一致");
        return G3M_VERIFY_FAILED;
    }
    return G3M_OK;
}

static int write_persistent_key_mapping(const uint8_t *mapping, size_t length,
                                        char *error_text, size_t error_capacity) {
    if (!mapping || length == 0 || length > sizeof(g_stage_original_mapping))
        return G3M_INVALID_ARGUMENT;
    if (hid_init() != 0) {
        set_error(error_text, error_capacity, "HIDAPI 初始化失败");
        return G3M_IO_FAILED;
    }
    hid_device *device = open_receiver(error_text, error_capacity);
    if (!device) return g3m_receiver_present() ? G3M_OPEN_FAILED : G3M_RECEIVER_NOT_FOUND;

    uint8_t response[64] = {0}, header[34] = {0};
    int result = ensure_online(device, error_text, error_capacity);
    int session_started = 0;
    if (result != G3M_OK) prefix_error(error_text, error_capacity, "检查鼠标在线状态");
    if (result == G3M_OK) {
        result = transact(device, 0x01, 0, 0, NULL, response, 1200,
                          error_text, error_capacity);
        if (result == G3M_OK) session_started = 1;
        else prefix_error(error_text, error_capacity, "开始按键映射会话");
    }
    if (result == G3M_OK) {
        result = read_chunked(device, 0x03, header, sizeof(header), 0,
                              G3M_DEFAULT_CHUNK, error_text, error_capacity);
        if (result != G3M_OK) prefix_error(error_text, error_capacity, "读取按键映射设备头");
    }
    if (result == G3M_OK) {
        // The Windows driver's optional command 0x0B live-preview path is
        // rejected by this G3M Pro firmware at offset 0, even for unchanged
        // bytes. Command 0x09 is the supported key-map writer on 320F:706E.
        result = write_chunked(device, 0x09, mapping, length, 0,
                               chunk_from_header(header), error_text, error_capacity);
    }
    if (session_started) {
        char end_error[512] = {0};
        int end_result = end_session(device, response, end_error, sizeof(end_error));
        if (result == G3M_OK && end_result != G3M_OK) {
            set_error(error_text, error_capacity, end_error);
            prefix_error(error_text, error_capacity, "结束按键映射会话");
            result = end_result;
        }
    }
    hid_close(device);
    return result;
}

static int write_live_key_mapping(const uint8_t *mapping, size_t length,
                                  char *error_text, size_t error_capacity) {
    if (!mapping || length == 0 || length > sizeof(g_stage_original_mapping))
        return G3M_INVALID_ARGUMENT;
    if (hid_init() != 0) {
        set_error(error_text, error_capacity, "HIDAPI 初始化失败");
        return G3M_IO_FAILED;
    }
    hid_device *device = open_receiver(error_text, error_capacity);
    if (!device) return g3m_receiver_present() ? G3M_OPEN_FAILED : G3M_RECEIVER_NOT_FOUND;

    // The original driver sends command 0x0B directly; unlike persistent
    // command 0x09 it does not wrap this live preview in 0x01/0x02.
    int result = ensure_online(device, error_text, error_capacity);
    if (result == G3M_OK) {
        result = write_chunked(device, 0x0B, mapping, length, 0,
                               g_stage_mapping_chunk, error_text, error_capacity);
    }
    hid_close(device);
    return result;
}

static int write_key_mapping(const uint8_t *mapping, size_t length,
                             char *error_text, size_t error_capacity) {
    int live_result = write_live_key_mapping(mapping, length,
                                             error_text, error_capacity);
    if (live_result == G3M_OK) return G3M_OK;

    // Some G3M Pro firmware revisions do not implement the volatile 0x0B
    // path. The verified original-driver fallback is persistent command 0x09.
    int result = write_persistent_key_mapping(mapping, length,
                                              error_text, error_capacity);
    if (result == G3M_OK && error_text && error_capacity) error_text[0] = '\0';
    return result;
}

int g3m_stage_button_monitor_start(uint8_t *mapped_slot,
                                   char *error_text, size_t error_capacity) {
    if (g_stage_monitor) {
        if (mapped_slot) *mapped_slot = (uint8_t)g_stage_monitor_slot;
        return G3M_OK;
    }
    if (hid_init() != 0) {
        set_error(error_text, error_capacity, "HIDAPI 初始化失败");
        return G3M_IO_FAILED;
    }

    hid_device *device = open_receiver(error_text, error_capacity);
    if (!device) return g3m_receiver_present() ? G3M_OPEN_FAILED : G3M_RECEIVER_NOT_FOUND;

    uint8_t response[64] = {0}, header[34] = {0}, mapping[510] = {0};
    int result = ensure_online(device, error_text, error_capacity);
    if (result == G3M_OK)
        result = transact(device, 0x01, 0, 0, NULL, response, 1200,
                          error_text, error_capacity);
    if (result == G3M_OK)
        result = read_chunked(device, 0x03, header, sizeof(header), 0,
                              G3M_DEFAULT_CHUNK, error_text, error_capacity);
    size_t slots = header[5];
    if (slots == 0 || slots > 170) {
        set_error(error_text, error_capacity, "设备返回了无效的按键数量");
        result = G3M_DEVICE_REJECTED;
    }
    if (result == G3M_OK)
        result = read_chunked(device, 0x07, mapping, slots * 3u, 0,
                              chunk_from_header(header), error_text, error_capacity);
    if (result == G3M_OK)
        result = end_session(device, response, error_text, error_capacity);
    hid_close(device);
    if (result != G3M_OK) return result;

    // 13 03 00 is the original driver's DPI Cycle assignment. 20 00 73 is
    // an unmodified F24 keyboard report. Accept the latter as recovery from
    // an earlier abnormal app termination, then restore it normally on quit.
    int cycle_slot = -1, cycle_count = 0, recovery_slot = -1, recovery_count = 0;
    for (size_t i = 0; i < slots; ++i) {
        const uint8_t *entry = mapping + i * 3u;
        if (entry[0] == 0x13 && entry[1] == 0x03 && entry[2] == 0x00) {
            cycle_slot = (int)i;
            ++cycle_count;
        }
        if (entry[0] == 0x20 && entry[1] == 0x00 && entry[2] == 0x73) {
            recovery_slot = (int)i;
            ++recovery_count;
        }
    }
    if (cycle_count == 1) g_stage_monitor_slot = cycle_slot;
    else if (cycle_count == 0 && recovery_count == 1) g_stage_monitor_slot = recovery_slot;
    else {
        set_error(error_text, error_capacity,
                  cycle_count > 1 ? "检测到多个 DPI 循环按键，未进行自动映射"
                                  : "未找到鼠标的 DPI 循环按键映射");
        g_stage_monitor_slot = -1;
        return G3M_DEVICE_REJECTED;
    }

    g_stage_mapping_length = slots * 3u;
    g_stage_mapping_chunk = chunk_from_header(header);
    memcpy(g_stage_original_mapping, mapping, g_stage_mapping_length);
    // In recovery mode, reconstruct the one runtime assignment changed by a
    // prior abnormal termination before keeping the clean restore copy.
    if (cycle_count == 0 && recovery_count == 1) {
        uint8_t *original = g_stage_original_mapping + g_stage_monitor_slot * 3;
        original[0] = 0x13; original[1] = 0x03; original[2] = 0x00;
    }
    uint8_t *remapped = mapping + g_stage_monitor_slot * 3;
    remapped[0] = 0x20; remapped[1] = 0x00; remapped[2] = 0x73;
    result = write_key_mapping(mapping, g_stage_mapping_length,
                               error_text, error_capacity);
    if (result != G3M_OK) {
        // A multi-chunk write may fail after some bytes have landed. Restore
        // the full captured mapping before clearing recovery state.
        char restore_error[512] = {0};
        int restore_result = write_key_mapping(g_stage_original_mapping,
                                               g_stage_mapping_length,
                                               restore_error, sizeof(restore_error));
        if (restore_result != G3M_OK) {
            set_error(error_text, error_capacity, restore_error);
            prefix_error(error_text, error_capacity, "恢复原始按键映射");
        }
        g_stage_monitor_slot = -1;
        g_stage_mapping_length = 0;
        return restore_result != G3M_OK ? restore_result : result;
    }

    g_stage_monitor = open_receiver(error_text, error_capacity);
    if (!g_stage_monitor) {
        (void)write_key_mapping(g_stage_original_mapping,
                                g_stage_mapping_length, NULL, 0);
        g_stage_monitor_slot = -1;
        g_stage_mapping_length = 0;
        return G3M_OPEN_FAILED;
    }
    if (hid_set_nonblocking(g_stage_monitor, 1) != 0) {
        set_hid_error(error_text, error_capacity, "启动 DPI 按键监听失败", g_stage_monitor);
        hid_close(g_stage_monitor);
        g_stage_monitor = NULL;
        (void)write_key_mapping(g_stage_original_mapping,
                                g_stage_mapping_length, NULL, 0);
        g_stage_monitor_slot = -1;
        g_stage_mapping_length = 0;
        return G3M_IO_FAILED;
    }
    g_stage_monitor_f24_down = 0;
    if (mapped_slot) *mapped_slot = (uint8_t)g_stage_monitor_slot;
    return G3M_OK;
}

int g3m_stage_button_monitor_poll(char *error_text, size_t error_capacity) {
    if (!g_stage_monitor) return 0;
    int pressed = 0;
    for (;;) {
        uint8_t input[128] = {0};
        int count = hid_read(g_stage_monitor, input, sizeof(input));
        if (count < 0) {
            set_hid_error(error_text, error_capacity, "读取 DPI 按键失败", g_stage_monitor);
            return G3M_IO_FAILED;
        }
        if (count == 0) break;
        if (input[0] != 0x01 || count < 8) continue;
        int f24_down = 0;
        for (int i = 2; i < count && i < 8; ++i) {
            if (input[i] == 0x73) { f24_down = 1; break; }
        }
        if (f24_down && !g_stage_monitor_f24_down) pressed = 1;
        g_stage_monitor_f24_down = f24_down;
    }
    return pressed;
}

int g3m_stage_button_monitor_stop(char *error_text, size_t error_capacity) {
    if (g_stage_monitor) {
        hid_close(g_stage_monitor);
        g_stage_monitor = NULL;
    }
    g_stage_monitor_f24_down = 0;
    if (g_stage_monitor_slot < 0 || g_stage_mapping_length == 0) return G3M_OK;

    size_t length = g_stage_mapping_length;
    int result = write_key_mapping(g_stage_original_mapping, length,
                                   error_text, error_capacity);
    if (result == G3M_OK) {
        g_stage_monitor_slot = -1;
        g_stage_mapping_length = 0;
    }
    return result;
}

uint16_t g3m_profile_raw_dpi(const uint8_t profile84[84], uint8_t stage) {
    if (!profile84 || stage >= 7) return 0;
    size_t base = 14u + 9u * stage;
    return (uint16_t)(profile84[base + 2] | ((uint16_t)profile84[base + 3] << 8));
}

uint32_t g3m_decode_dpi(const uint8_t header34[34], uint16_t raw) {
    if (!header34) return raw;
    uint16_t sensor = (uint16_t)(header34[9] | ((uint16_t)header34[10] << 8));
    uint32_t step = header34[11] ? header34[11] : 1;
    uint32_t base = (uint16_t)(header34[14] | ((uint16_t)header34[15] << 8));
    if (sensor == 13093) {
        if (raw > 48) return base + 200u * (raw - 48u) + 48u * step;
        return base + raw * step;
    }
    if (sensor == 13193 || sensor == 13205) return base + raw * step;
    return raw * step;
}

uint16_t g3m_encode_dpi(const uint8_t header34[34], uint32_t dpi) {
    if (!header34) return (uint16_t)dpi;
    uint16_t sensor = (uint16_t)(header34[9] | ((uint16_t)header34[10] << 8));
    uint32_t step = header34[11] ? header34[11] : 1;
    uint32_t base = (uint16_t)(header34[14] | ((uint16_t)header34[15] << 8));
    uint32_t raw = 0;
    if (sensor == 13093) {
        uint32_t threshold = base + 48u * step;
        raw = dpi <= threshold ? (dpi > base ? (dpi - base + step / 2) / step : 0)
                               : 48u + (dpi - threshold + 100u) / 200u;
    } else if (sensor == 13193 || sensor == 13205) {
        raw = dpi > base ? (dpi - base + step / 2) / step : 0;
    } else {
        raw = (dpi + step / 2) / step;
    }
    return raw > 0xFFFFu ? 0xFFFFu : (uint16_t)raw;
}
