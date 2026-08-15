#include <assert.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <wchar.h>

#define hid_init mock_hid_init
#define hid_enumerate mock_hid_enumerate
#define hid_free_enumeration mock_hid_free_enumeration
#define hid_open_path mock_hid_open_path
#define hid_close mock_hid_close
#define hid_write mock_hid_write
#define hid_read_timeout mock_hid_read_timeout
#define hid_read mock_hid_read
#define hid_set_nonblocking mock_hid_set_nonblocking
#define hid_error mock_hid_error
#define hid_darwin_set_open_exclusive mock_hid_darwin_set_open_exclusive

#include "../../Sources/CHIDBridge/CHIDBridge.c"

static struct hid_device_info fake_info;
static uint8_t fake_header[34];
static uint8_t fake_mapping[126];
static uint8_t pending_response[64];
static int response_ready;
static int next_handle = 1;
static int inject_f24;
static int command_09_chunks;
static int command_0b_attempts;
static int close_count;

int mock_hid_init(void) { return 0; }
void mock_hid_darwin_set_open_exclusive(int value) { (void)value; }

struct hid_device_info *mock_hid_enumerate(unsigned short vendor_id,
                                           unsigned short product_id) {
    assert(vendor_id == G3M_VID && product_id == G3M_PID);
    memset(&fake_info, 0, sizeof(fake_info));
    fake_info.path = "MOCK";
    fake_info.vendor_id = G3M_VID;
    fake_info.product_id = G3M_PID;
    fake_info.interface_number = 1;
    fake_info.usage_page = 0xFF1C;
    fake_info.usage = 0x0092;
    return &fake_info;
}

void mock_hid_free_enumeration(struct hid_device_info *devs) { (void)devs; }

hid_device *mock_hid_open_path(const char *path) {
    assert(strcmp(path, "MOCK") == 0);
    return (hid_device *)(uintptr_t)next_handle++;
}

void mock_hid_close(hid_device *device) {
    assert(device != NULL);
    ++close_count;
}

static void make_response(const unsigned char *request) {
    memset(pending_response, 0, sizeof(pending_response));
    pending_response[0] = 0x04;
    pending_response[3] = request[3];
    uint8_t command = request[3];
    uint8_t length = request[4];
    uint16_t offset = (uint16_t)(request[5] | ((uint16_t)request[6] << 8));
    if (command == 0xAA) pending_response[8] = 0xFF;
    if (command == 0x03) memcpy(pending_response + 8, fake_header + offset, length);
    if (command == 0x07) memcpy(pending_response + 8, fake_mapping + offset, length);
    if (command == 0x0B) {
        pending_response[7] = 0xFF;
        ++command_0b_attempts;
    }
    if (command == 0x09) {
        memcpy(fake_mapping + offset, request + 8, length);
        ++command_09_chunks;
    }
    response_ready = 1;
}

int mock_hid_write(hid_device *device, const unsigned char *data, size_t length) {
    assert(device != NULL && length == 64);
    make_response(data);
    return 64;
}

int mock_hid_read_timeout(hid_device *device, unsigned char *data,
                          size_t length, int milliseconds) {
    (void)device; (void)milliseconds;
    if (!response_ready) return 0;
    assert(length >= 64);
    memcpy(data, pending_response, 64);
    response_ready = 0;
    return 64;
}

int mock_hid_set_nonblocking(hid_device *device, int nonblock) {
    assert(device != NULL && nonblock == 1);
    return 0;
}

int mock_hid_read(hid_device *device, unsigned char *data, size_t length) {
    (void)device;
    if (!inject_f24) return 0;
    assert(length >= 8);
    memset(data, 0, 8);
    data[0] = 0x01;
    data[2] = 0x73;
    inject_f24 = 0;
    return 8;
}

const wchar_t *mock_hid_error(hid_device *device) {
    (void)device;
    return L"mock error";
}

int main(void) {
    memset(fake_header, 0, sizeof(fake_header));
    fake_header[5] = 42;
    fake_header[6] = 24;
    memset(fake_mapping, 0xA0, sizeof(fake_mapping));
    fake_mapping[7 * 3 + 0] = 0x13;
    fake_mapping[7 * 3 + 1] = 0x03;
    fake_mapping[7 * 3 + 2] = 0x00;

    char error[512] = {0};
    uint8_t slot = 0xFF;
    assert(g3m_stage_button_monitor_start(&slot, error, sizeof(error)) == G3M_OK);
    assert(slot == 7);
    assert(fake_mapping[21] == 0x20 && fake_mapping[22] == 0x00 && fake_mapping[23] == 0x73);
    assert(command_09_chunks == 6); // 126 bytes at the device's 24-byte chunk size.
    assert(command_0b_attempts == 1); // unsupported live path falls back once.

    inject_f24 = 1;
    assert(g3m_stage_button_monitor_poll(error, sizeof(error)) == 1);
    assert(g3m_stage_button_monitor_poll(error, sizeof(error)) == 0);

    // A release report resets edge detection, allowing the next press.
    unsigned char release[8] = {1};
    (void)release;
    g_stage_monitor_f24_down = 0;
    inject_f24 = 1;
    assert(g3m_stage_button_monitor_poll(error, sizeof(error)) == 1);

    assert(g3m_stage_button_monitor_stop(error, sizeof(error)) == G3M_OK);
    assert(fake_mapping[21] == 0x13 && fake_mapping[22] == 0x03 && fake_mapping[23] == 0x00);
    assert(command_09_chunks == 12);
    assert(command_0b_attempts == 2);
    assert(close_count >= 4);
    puts("stage monitor mock: PASS");
    return 0;
}
