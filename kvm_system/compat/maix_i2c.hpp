// SPDX-License-Identifier: GPL-3.0-only
#pragma once

#include <stdint.h>

namespace maix::peripheral::i2c {

enum Mode { MASTER = 0 };

class I2C {
public:
	// Opens /dev/i2c-<id>. A bus that is absent is not an error: writes to
	// it then fail with -ERR_IO. Nothing is sent before writeto().
	I2C(int id, Mode mode);
	~I2C();
	// Returns len, or a negative err::Err.
	int writeto(int addr, const uint8_t *data, int len);

private:
	int _fd = -1;
};

} // namespace maix::peripheral::i2c
