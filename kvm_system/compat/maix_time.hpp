// SPDX-License-Identifier: GPL-3.0-only
#pragma once

#include <stdint.h>

namespace maix::time {
uint64_t time_ms();  // wall clock, as in MaixCDK
uint64_t ticks_ms(); // monotonic
void sleep_ms(uint64_t ms);
} // namespace maix::time
