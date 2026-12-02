#ifndef PORT_SWITCH_DDC_H
#define PORT_SWITCH_DDC_H

#include <stdint.h>

// List and capabilities return bytes written, excluding the trailing NUL,
// or a negative errno. Target lines are vendor:model:token:displayID:name.
// A displayID of zero identifies a sink that is outside the macOS desktop.
int port_switch_ddc_list_targets(char *output, uint32_t size);
int port_switch_ddc_capabilities_for(const char *target, char *output, uint32_t size);

// Target is the exact vendor:model:token returned by list_targets.
// Get and set return zero on success or a positive errno.
int port_switch_ddc_get_input_for(const char *target, uint16_t *value, char *error, uint32_t size);
int port_switch_ddc_set_input_for(const char *target, uint16_t value, char *error, uint32_t size);
int port_switch_ddc_get_vcp_for(const char *target, uint8_t vcp, uint16_t *current, uint16_t *maximum, char *error, uint32_t size);
int port_switch_ddc_set_vcp_for(const char *target, uint8_t vcp, uint16_t value, char *error, uint32_t size);

#endif
