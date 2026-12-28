// SPDX-License-Identifier: BSD-3-Clause
// gluur-card: the places on the card that no file system has, and the guard over a system on trial.
//
//   gluur-card mark                      prints NUMBER KEPT ONCE, such as "7 a no"; status 1 if both copies are damaged
//   gluur-card mark KEPT ONCE            replaces the older copy, such as "mark b no"
//   gluur-card link NUMBER START COUNT   adds logical partition 8 or 9, in sectors, behind the one before it
//   gluur-card guard                     see guard() below
//
// The format of the mark: images/nanokvm/mark.py in gluur/gluur.
#define _GNU_SOURCE // O_DIRECT
#include <errno.h>
#include <fcntl.h>
#include <linux/blkpg.h>
#include <linux/watchdog.h>
#include <signal.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/reboot.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

#define SECTOR 512
static const uint32_t PLACES[2] = {0x18000, 0x18400};
#define LAST 0xffff0000u // far below the largest number, so that the boot loader always finds a next one
#define STAYS "/run/gluur-system-stays" // the server makes it when it has started in a system on trial
#define EXTENDED 0x98800u // 305 MiB; the tables of partitions 5, 6, ... follow each other, 8 sectors apart
#define TABLE(number) (EXTENDED + ((number) - 5) * 8)

static const char *disk(void)
{
	const char *path = getenv("GLUUR_CARD"); // a plain file, for tests
	return path != NULL ? path : "/dev/mmcblk0";
}

static void die(const char *what)
{
	fprintf(stderr, "gluur-card: %s: %s\n", what, errno != 0 ? strerror(errno) : "wrong");
	exit(2);
}

// From the card itself and not from memory. The kernel of the board has no posix_fadvise(). A plain file, for tests, may not know O_DIRECT.
static int read_sector(int fd, uint32_t sector, unsigned char *to)
{
	static unsigned char buffer[4096] __attribute__((aligned(4096)));
	off_t at = (off_t)sector * SECTOR, page = at & ~(off_t)4095;
	int flags = fcntl(fd, F_GETFL), direct = flags >= 0 && fcntl(fd, F_SETFL, flags | O_DIRECT) == 0;
	ssize_t got = pread(fd, buffer, sizeof buffer, page);
	if (direct && fcntl(fd, F_SETFL, flags) != 0)
		return -1;
	if (got < 0 && errno == EINVAL && direct)
		got = pread(fd, buffer, sizeof buffer, page);
	if (got != (ssize_t)sizeof buffer)
		return -1;
	memcpy(to, buffer + (at - page), SECTOR);
	return 0;
}

static void write_sector(int fd, uint32_t sector, const unsigned char *data)
{
	unsigned char back[SECTOR];
	errno = 0;
	if (pwrite(fd, data, SECTOR, (off_t)sector * SECTOR) != SECTOR || fsync(fd) != 0)
		die("write");
	if (read_sector(fd, sector, back) != 0 || memcmp(back, data, SECTOR) != 0)
		die("the card has other data than was written");
}

struct mark {
	uint32_t n;
	char kept; // 'a', 'b', or 0 if the copy does not count
	int once;
};

static uint32_t crc32(const unsigned char *data, size_t size)
{
	uint32_t crc = ~0u;
	while (size-- > 0) {
		crc ^= *data++;
		for (int i = 0; i < 8; i++)
			crc = crc >> 1 ^ (crc & 1 ? 0xedb88320u : 0);
	}
	return ~crc;
}

static struct mark decode(const unsigned char *block)
{
	struct mark m = {0, 0, 0}, none = m;
	int version = 0;
	uint32_t sum = block[0] | block[1] << 8 | block[2] << 16 | (uint32_t)block[3] << 24;
	if (crc32(block + 4, SECTOR - 4) != sum || block[SECTOR - 1] != 0)
		return none;
	for (const char *line = (const char *)block + 4; *line != 0; line += strlen(line) + 1) {
		const char *value = strchr(line, '=');
		size_t name = value != NULL ? (size_t)(value - line) : 0;
		if (value++ == NULL)
			continue;
		if (name == 10 && strncmp(line, "gluur_mark", name) == 0)
			version = strcmp(value, "1") == 0;
		else if (name == 7 && strncmp(line, "gluur_n", name) == 0)
			m.n = strncmp(value, "0x", 2) == 0 && strlen(value) <= 10 && strspn(value + 2, "0123456789abcdef") == strlen(value + 2) ? strtoul(value, NULL, 16) : 0;
		else if (name == 10 && strncmp(line, "gluur_keep", name) == 0)
			m.kept = strcmp(value, "a") == 0 || strcmp(value, "b") == 0 ? *value : 0;
		else if (name == 10 && strncmp(line, "gluur_once", name) == 0)
			m.once = strcmp(value, "yes") == 0;
	}
	return version && m.n > 0 && m.kept != 0 ? m : none;
}

// The mark that counts, and where the next one goes
static struct mark read_mark(int fd, uint32_t *older)
{
	struct mark m[2] = {{0, 0, 0}, {0, 0, 0}};
	unsigned char block[SECTOR];
	for (int i = 0; i < 2; i++)
		if (read_sector(fd, PLACES[i], block) == 0)
			m[i] = decode(block);
	int newer = m[1].kept != 0 && (m[0].kept == 0 || m[1].n > m[0].n);
	if (older != NULL)
		*older = PLACES[m[newer].kept != 0 ? !newer : 0];
	return m[newer];
}

static void write_copy(int fd, uint32_t place, uint32_t n, char kept, int once)
{
	unsigned char block[SECTOR] = {0};
	snprintf((char *)block + 4, SECTOR - 4, "gluur_mark=1%cgluur_n=0x%x%cgluur_keep=%c%cgluur_once=%s", 0, n, 0, kept, 0, once ? "yes" : "no");
	uint32_t sum = crc32(block + 4, SECTOR - 4);
	for (int i = 0; i < 4; i++)
		block[i] = sum >> 8 * i;
	write_sector(fd, place, block);
}

static void write_mark(int fd, char kept, int once)
{
	uint32_t older;
	struct mark now = read_mark(fd, &older);
	if (now.n < LAST) {
		write_copy(fd, older, now.n + 1, kept, once);
		return;
	}
	// The numbers begin again. After each of the two steps the old or the new mark counts.
	write_copy(fd, older, 1, kept, once);
	write_copy(fd, older == PLACES[0] ? PLACES[1] : PLACES[0], 2, kept, once);
}

static void put32(unsigned char *at, uint32_t value)
{
	for (int i = 0; i < 4; i++)
		at[i] = value >> 8 * i;
}

static void entry(unsigned char *at, unsigned char kind, uint32_t start, uint32_t count)
{
	static const unsigned char far[3] = {0xfe, 0xff, 0xff}; // no cylinder numbers: only start and count
	at[0] = 0;
	memcpy(at + 1, far, 3);
	at[4] = kind;
	memcpy(at + 5, far, 3);
	put32(at + 8, start);
	put32(at + 12, count);
}

// First the table of the new partition, then the link to it. Until that single sector is written, the partition does not exist.
static void link_partition(int fd, int number, uint32_t start, uint32_t count)
{
	unsigned char table[SECTOR] = {0}, before[SECTOR];
	uint32_t at = TABLE(number);
	entry(table + 446, 0x83, start - at, count);
	table[510] = 0x55;
	table[511] = 0xaa;
	errno = 0;
	if (read_sector(fd, TABLE(number - 1), before) != 0 || before[510] != 0x55 || before[511] != 0xaa || before[450] == 0)
		die("there is no table of the partition before");
	if (before[466] != 0)
		die("there is a link already");
	write_sector(fd, at, table);
	entry(before + 462, 0x05, at - EXTENDED, start + count - at);
	write_sector(fd, TABLE(number - 1), before);

	struct blkpg_partition part = {.start = (long long)start * SECTOR, .length = (long long)count * SECTOR, .pno = number};
	struct blkpg_ioctl_arg arg = {.op = BLKPG_ADD_PARTITION, .datalen = sizeof part, .data = &part};
	if (getenv("GLUUR_CARD") == NULL && ioctl(fd, BLKPG, &arg) != 0)
		die("the kernel does not take the partition");
}

static long uptime(void)
{
	struct timespec t;
	clock_gettime(CLOCK_BOOTTIME, &t);
	return t.tv_sec;
}

static int word(const char *line, const char *name, char *value, size_t size)
{
	const char *at = strstr(line, name);
	if (at == NULL || (at != line && at[-1] != ' '))
		return 0;
	snprintf(value, size, "%.*s", (int)strcspn(at + strlen(name), " \n"), at + strlen(name));
	return 1;
}

// Runs from the first moment, outside of all services. It feeds the hardware watchdog, as soon as that is there. If this is a trial and
// neither the server nor the mark says after 15 minutes that this system stays, it restarts the device: in order, and by force two
// minutes later. The boot loader has cleared the mark, so the other system starts then.
#define STEP 5
#define TRIAL 900
#define PATIENCE 120
static void guard(void)
{
	// Only one works; the next one waits for its end.
	struct sockaddr_un name = {.sun_family = AF_UNIX, .sun_path = "\0gluur-guard"};
	int lock = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
	while (lock >= 0 && bind(lock, (struct sockaddr *)&name, offsetof(struct sockaddr_un, sun_path) + 12) != 0)
		sleep(STEP);
	// Whoever ends it leaves the watchdog running: that also covers the end of the system.
	signal(SIGTERM, SIG_IGN);
	signal(SIGINT, SIG_IGN);
	signal(SIGHUP, SIG_IGN);

	int dog = -1, known = 0, trial = 0;
	long limit = TRIAL, asked = 0;
	char running[4] = "";
	for (;;) {
		if (!known) {
			// Not there before /proc is mounted
			char line[2048] = "", value[16];
			int fd = open("/proc/cmdline", O_RDONLY | O_CLOEXEC);
			ssize_t got = fd >= 0 ? read(fd, line, sizeof line - 1) : -1;
			if (fd >= 0)
				close(fd);
			if (got > 0) {
				known = 1;
				word(line, "gluur.system=", running, sizeof running);
				trial = word(line, "gluur.start=", value, sizeof value) && strcmp(value, "trial") == 0;
				if (word(line, "gluur.limit=", value, sizeof value) && atol(value) > 0)
					limit = atol(value); // for tests
			}
		}
		if (dog < 0 && (dog = open("/dev/watchdog", O_WRONLY | O_CLOEXEC)) >= 0) {
			int seconds = 60;
			ioctl(dog, WDIOC_SETTIMEOUT, &seconds);
		}
		if (dog >= 0 && (asked == 0 || uptime() <= asked + PATIENCE) && write(dog, ".", 1) != 1) {
			close(dog);
			dog = -1;
		}
		if (trial && asked == 0 && access(STAYS, F_OK) == 0)
			trial = 0;
		if (trial && asked == 0) {
			int fd = open(disk(), O_RDONLY | O_CLOEXEC);
			if (fd >= 0) {
				if (read_mark(fd, NULL).kept == *running)
					trial = 0;
				close(fd);
			}
			if (trial && uptime() > limit) {
				asked = uptime();
				if (fork() == 0) {
					signal(SIGTERM, SIG_DFL);
					execl("/bin/busybox", "logger", "-p", "daemon.crit", "gluur: the server of this system did not say that it runs, back to the one before", (char *)NULL);
					_exit(1);
				}
				kill(1, SIGTERM); // init: restart in order
			}
		}
		if (asked != 0 && uptime() > asked + PATIENCE) {
			if (fork() == 0) {
				sync(); // may hang
				_exit(0);
			}
			sleep(10);
			reboot(RB_AUTOBOOT);
		}
		while (waitpid(-1, NULL, WNOHANG) > 0)
			;
		sleep(STEP);
	}
}

int main(int argc, char **argv)
{
	const char *what = argc > 1 ? argv[1] : "";
	if (strcmp(what, "guard") == 0 && argc == 2)
		guard();
	int marks = strcmp(what, "mark") == 0, links = strcmp(what, "link") == 0 && argc == 5;
	int fd = open(disk(), (marks && argc == 2 ? O_RDONLY : O_RDWR) | O_CLOEXEC);
	if (marks && argc == 2) {
		if (fd < 0)
			die(disk());
		struct mark m = read_mark(fd, NULL);
		if (m.kept == 0) {
			puts("0 - -");
			return 1;
		}
		printf("%u %c %s\n", m.n, m.kept, m.once ? "yes" : "no");
	} else if (marks && argc == 4 && (strcmp(argv[2], "a") == 0 || strcmp(argv[2], "b") == 0) && (strcmp(argv[3], "yes") == 0 || strcmp(argv[3], "no") == 0)) {
		if (fd < 0)
			die(disk());
		write_mark(fd, *argv[2], *argv[3] == 'y');
	} else if (links && (atoi(argv[2]) == 8 || atoi(argv[2]) == 9) && atoll(argv[3]) > EXTENDED && atoll(argv[4]) > 0 && atoll(argv[3]) + atoll(argv[4]) <= UINT32_MAX) {
		if (fd < 0)
			die(disk());
		link_partition(fd, atoi(argv[2]), strtoul(argv[3], NULL, 10), strtoul(argv[4], NULL, 10));
	} else {
		fprintf(stderr, "usage: gluur-card mark [a|b yes|no] | link 8|9 START COUNT | guard\n");
		return 2;
	}
	return 0;
}
