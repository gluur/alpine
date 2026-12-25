// SPDX-License-Identifier: GPL-3.0-only
// Takes the place of compat/maix_i2c.cpp in tests: writes every transfer to
// the file named by I2C_TRACE. An address in I2C_ABSENT ("0x3d") fails.
#include "maix_basic.hpp"
#include "maix_i2c.hpp"

namespace maix::peripheral::i2c {

static FILE *trace()
{
	static FILE *fp;
	if (fp == NULL) {
		fp = fopen(getenv("I2C_TRACE"), "a");
		setvbuf(fp, NULL, _IOLBF, 0);
	}
	return fp;
}

I2C::I2C(int id, Mode) : _fd(id) { fprintf(trace(), "open %d\n", id); }
I2C::~I2C() {}

int I2C::writeto(int addr, const uint8_t *data, int len)
{
	const char *absent = getenv("I2C_ABSENT");
	bool fail = absent != NULL && strtol(absent, NULL, 0) == addr;
	flockfile(trace());
	fprintf(trace(), "%d %02x", _fd, addr);
	for (int i = 0; i < len; i++)
		fprintf(trace(), " %02x", data[i]);
	fprintf(trace(), "%s\n", fail ? " refused" : "");
	funlockfile(trace());
	return fail ? -err::ERR_IO : len;
}

} // namespace maix::peripheral::i2c
