#ifndef CHIDBRIDGE_H
#define CHIDBRIDGE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

enum {
    G3M_OK = 0,
    G3M_MOUSE_OFFLINE = 1,
    G3M_RECEIVER_NOT_FOUND = -1,
    G3M_OPEN_FAILED = -2,
    G3M_IO_FAILED = -3,
    G3M_TIMEOUT = -4,
    G3M_DEVICE_REJECTED = -5,
    G3M_INVALID_ARGUMENT = -6,
    G3M_VERIFY_FAILED = -7
};

int g3m_receiver_present(void);
int g3m_input_monitoring_status(void);
int g3m_request_input_monitoring(void);
int g3m_read_snapshot(uint8_t profile84[84], uint8_t header34[34],
                      uint8_t *profile_index, uint8_t *battery_percent,
                      char *error_text, size_t error_capacity);
int g3m_set_active_stage(uint8_t stage, char *error_text, size_t error_capacity);
int g3m_set_polling_rate(uint8_t rate_index, char *error_text, size_t error_capacity);
int g3m_write_profile_verified(const uint8_t profile84[84], uint8_t profile_index,
                               uint8_t readback84[84],
                               char *error_text, size_t error_capacity);

// While the app is open, temporarily expose the mouse's firmware-only DPI
// Cycle button as an F24 keyboard report. This lets macOS observe the press,
// advance the verified DPI stage, and keep the UI and sensor synchronized.
// The original DPI Cycle assignment is restored by stop().
int g3m_stage_button_monitor_start(uint8_t *mapped_slot,
                                   char *error_text, size_t error_capacity);
int g3m_stage_button_monitor_poll(char *error_text, size_t error_capacity);
int g3m_stage_button_monitor_stop(char *error_text, size_t error_capacity);

uint16_t g3m_profile_raw_dpi(const uint8_t profile84[84], uint8_t stage);
uint32_t g3m_decode_dpi(const uint8_t header34[34], uint16_t raw);
uint16_t g3m_encode_dpi(const uint8_t header34[34], uint32_t dpi);

#ifdef __cplusplus
}
#endif

#endif
