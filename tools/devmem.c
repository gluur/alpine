// SPDX-License-Identifier: BSD-3-Clause
// devmem ADDRESS [WIDTH [VALUE]], as in BusyBox. Alpine's BusyBox is built
// without it, and the board setup needs it for the pin registers.
#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>

static uint64_t number(const char *text)
{
	char *end;
	errno = 0;
	uint64_t value = strtoull(text, &end, 0);
	if (errno != 0 || end == text || *end != '\0' || *text == '-') {
		fprintf(stderr, "devmem: not a number: %s\n", text);
		exit(1);
	}
	return value;
}

int main(int argc, char **argv)
{
	if (argc < 2 || argc > 4) {
		fprintf(stderr, "usage: devmem ADDRESS [WIDTH [VALUE]]\n");
		return 1;
	}
	uint64_t address = number(argv[1]);
	uint64_t width = argc > 2 ? number(argv[2]) : 32;
	uint64_t value = argc > 3 ? number(argv[3]) : 0;
	if ((width != 8 && width != 16 && width != 32 && width != 64) || address % (width / 8) != 0 ||
		(width < 64 && value >> width != 0)) {
		fprintf(stderr, "devmem: bad width, alignment or value\n");
		return 1;
	}

	const char *path = getenv("DEVMEM_FILE"); // a plain file, for tests
	int fd = open(path != NULL ? path : "/dev/mem", (argc > 3 ? O_RDWR : O_RDONLY) | O_SYNC);
	if (fd < 0) {
		perror("devmem: open");
		return 1;
	}
	uint64_t page = (uint64_t)sysconf(_SC_PAGESIZE);
	void *map = mmap(NULL, page, argc > 3 ? PROT_READ | PROT_WRITE : PROT_READ, MAP_SHARED, fd,
		(off_t)(address & ~(page - 1)));
	if (map == MAP_FAILED) {
		perror("devmem: mmap");
		return 1;
	}
	volatile void *p = (char *)map + (address & (page - 1));

	if (argc > 3) {
		switch (width) {
		case 8: *(volatile uint8_t *)p = (uint8_t)value; break;
		case 16: *(volatile uint16_t *)p = (uint16_t)value; break;
		case 32: *(volatile uint32_t *)p = (uint32_t)value; break;
		default: *(volatile uint64_t *)p = value;
		}
		return 0;
	}
	switch (width) {
	case 8: value = *(volatile uint8_t *)p; break;
	case 16: value = *(volatile uint16_t *)p; break;
	case 32: value = *(volatile uint32_t *)p; break;
	default: value = *(volatile uint64_t *)p;
	}
	printf("0x%0*llX\n", (int)(width / 4), (unsigned long long)value);
	return 0;
}
