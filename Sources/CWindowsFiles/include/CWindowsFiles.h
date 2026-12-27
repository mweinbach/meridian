#pragma once
#include <stdint.h>

int32_t meridian_open_cache_reader(const uint16_t *path);
uint32_t meridian_install_file(const uint16_t *source, const uint16_t *target);
