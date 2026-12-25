// SPDX-License-Identifier: GPL-3.0-only
#include "maix_i2c.hpp"
#include "maix_basic.hpp"

#include <fcntl.h>
#include <linux/i2c-dev.h>
#include <sys/ioctl.h>
#include <unistd.h>

namespace maix::peripheral::i2c {

I2C::I2C(int id, Mode)
{
	char path[32];
	snprintf(path, sizeof(path), "/dev/i2c-%d", id);
	_fd = ::open(path, O_RDWR | O_CLOEXEC);
	if (_fd < 0)
		printf("cannot open %s\n", path);
}

I2C::~I2C()
{
	if (_fd >= 0)
		::close(_fd);
}

int I2C::writeto(int addr, const uint8_t *data, int len)
{
	// I2C_SLAVE, not I2C_SLAVE_FORCE: an address that belongs to a kernel
	// driver is refused.
	if (_fd < 0 || ioctl(_fd, I2C_SLAVE, addr) != 0)
		return -err::ERR_IO;
	if (::write(_fd, data, len) != len) {
		log::error("write failed");
		return -err::ERR_IO;
	}
	return len;
}

} // namespace maix::peripheral::i2c
