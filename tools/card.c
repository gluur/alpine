// SPDX-License-Identifier: BSD-3-Clause
// gluur-card: the places on the card that no file system has, and the guard over a system on trial.
//
//   gluur-card mark                      prints NUMBER KEPT ONCE, such as "7 a no"; status 1 if both copies are damaged
//   gluur-card mark KEPT ONCE            replaces the older copy, such as "mark b no"
//   gluur-card idle [MINUTES]            prints or stores the time after which the USB drive closes: 0, 1, 5, 15 or 60, or "default" for none
//   gluur-card drive                     asks the boot loader for the USB drive at the next start; status 1 if not now
//   gluur-card seen KEPT                 the kept system runs, and the note that the other one did not stay is not needed any more
//   gluur-card link NUMBER START COUNT   adds logical partition 8 or 9, in sectors, behind the one before it
//   gluur-card guard                     see guard() below
//   gluur-card answers ADDRESS PORT      whether the server there answers over TLS: status 0, or 1 if not, or 3 if it has too many connections
//
// The format of the mark: images/nanokvm/mark.py in gluur/gluur.
#define _GNU_SOURCE // O_DIRECT
#include <arpa/inet.h>
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <linux/blkpg.h>
#include <linux/watchdog.h>
#include <netinet/in.h>
#include <signal.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/prctl.h>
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
	if (path != NULL)
		return path;
	// The one with the root partition: "common.sh" says why these two.
	char line[2048] = "";
	int fd = open("/proc/cmdline", O_RDONLY | O_CLOEXEC);
	ssize_t got = fd >= 0 ? read(fd, line + 1, sizeof line - 2) : 0;
	*line = ' ';
	if (fd >= 0)
		close(fd);
	return got > 0 && strstr(line, " root=/dev/mmcblk1p") != NULL ? "/dev/mmcblk1" : "/dev/mmcblk0";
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
	int once; // one of ONCE
	int tried; // the boot loader started the other system once, and nobody has written the mark since then
	int idle; // gluur_page_idle, or -1 without it. Every write of the mark keeps it.
};

static const char *const ONCE[3] = {"no", "yes", "usb"};

static int minutes(const char *text)
{
	static const char *const known[5] = {"0", "1", "5", "15", "60"};
	for (int i = 0; i < 5; i++)
		if (strcmp(text, known[i]) == 0)
			return atoi(text);
	return -1;
}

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
	struct mark m = {0, 0, 0, 0, -1}, none = m;
	int version = 0, nothing = 0;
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
			m.once = strcmp(value, "yes") == 0 ? 1 : strcmp(value, "usb") == 0 ? 2 : 0, nothing = strcmp(value, "no") == 0;
		else if (name == 15 && strncmp(line, "gluur_page_idle", name) == 0)
			m.idle = minutes(value);
		else if (name == 11 && strncmp(line, "gluur_tried", name) == 0)
			m.tried = strcmp(value, "yes") == 0;
	}
	m.tried = m.tried && nothing;
	return version && m.n > 0 && m.kept != 0 ? m : none;
}

// The mark that counts, and where the next one goes
static struct mark read_mark(int fd, uint32_t *older)
{
	struct mark m[2] = {{0, 0, 0, 0, -1}, {0, 0, 0, 0, -1}};
	unsigned char block[SECTOR];
	for (int i = 0; i < 2; i++)
		if (read_sector(fd, PLACES[i], block) == 0)
			m[i] = decode(block);
	int newer = m[1].kept != 0 && (m[0].kept == 0 || m[1].n > m[0].n);
	if (older != NULL)
		*older = PLACES[m[newer].kept != 0 ? !newer : 0];
	return m[newer];
}

static void write_copy(int fd, uint32_t place, struct mark m)
{
	unsigned char block[SECTOR] = {0};
	char *text = (char *)block + 4;
	int used = snprintf(text, SECTOR - 4, "gluur_mark=1%cgluur_n=0x%x%cgluur_keep=%c%cgluur_once=%s", 0, m.n, 0, m.kept, 0, ONCE[m.once]) + 1;
	if (m.idle >= 0)
		used += snprintf(text + used, SECTOR - 4 - used, "gluur_page_idle=%d", m.idle) + 1;
	if (m.tried)
		snprintf(text + used, SECTOR - 4 - used, "gluur_tried=yes");
	uint32_t sum = crc32(block + 4, SECTOR - 4);
	for (int i = 0; i < 4; i++)
		block[i] = sum >> 8 * i;
	write_sector(fd, place, block);
}

// Replaces the older copy with this one. Its number is chosen here.
static void store(int fd, struct mark next)
{
	uint32_t older;
	struct mark now = read_mark(fd, &older);
	if (now.n < LAST) {
		next.n = now.n + 1;
		write_copy(fd, older, next);
		return;
	}
	// The numbers begin again. After each of the two steps the old or the new mark counts.
	next.n = 1;
	write_copy(fd, older, next);
	next.n = 2;
	write_copy(fd, older == PLACES[0] ? PLACES[1] : PLACES[0], next);
}

// A new choice of the system: the note of the boot loader goes, and the time of the USB drive stays.
static void write_mark(int fd, char kept, int once)
{
	struct mark next = read_mark(fd, NULL);
	next.kept = kept;
	next.once = once;
	next.tried = 0;
	store(fd, next);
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

// In a process of its own: that may wait.
static void say(const char *text)
{
	if (fork() == 0) {
		signal(SIGTERM, SIG_DFL);
		execl("/bin/busybox", "logger", "-p", "daemon.crit", text, (char *)NULL);
		_exit(1);
	}
}

static int read_text(const char *path, char *to, size_t size)
{
	int fd = open(path, O_RDONLY | O_CLOEXEC);
	ssize_t got = fd >= 0 ? read(fd, to, size - 1) : -1;
	if (fd >= 0)
		close(fd);
	to[got > 0 ? got : 0] = 0;
	return got > 0 ? (int)got : 0;
}

// Connections to a local port, open ones and those that wait
static int connections(int port)
{
	static const char *const lists[2] = {"/proc/net/tcp", "/proc/net/tcp6"};
	int found = 0;
	for (int i = 0; i < 2; i++) {
		char line[512];
		unsigned int local, state;
		FILE *f = fopen(lists[i], "re");
		while (f != NULL && fgets(line, sizeof line, f) != NULL)
			// Not those that listen (0x0a) and those that are over (0x06)
			found += sscanf(line, " %*d: %*[0-9A-F]:%x %*[0-9A-F]:%*x %x", &local, &state) == 2 && (int)local == port && state != 0x0a && state != 0x06;
		if (f != NULL)
			fclose(f);
	}
	return found;
}

// The first message of TLS 1.3, for which every server has an answer. The key is a point that everybody knows: nothing secret follows.
static const unsigned char HELLO[] = {
	0x16, 3, 1, 0, 142, 1, 0, 0, 138, 3, 3, // record, client hello, version
	'g', 'l', 'u', 'u', 'r', '-', 'c', 'a', 'r', 'd', ' ', 'l', 'o', 'o', 'k', 's', ' ', 'f', 'o', 'r', ' ', 't', 'h', 'e', ' ', 's', 'e', 'r', 'v', 'e', 'r', '.',
	0, 0, 6, 0x13, 1, 0x13, 2, 0x13, 3, 1, 0, 0, 91, // no session, three ciphers, no compression, 91 bytes of extensions
	0, 0x2b, 0, 3, 2, 3, 4, // TLS 1.3
	0, 0x0a, 0, 4, 0, 2, 0, 0x1d, // X25519
	0, 0x0d, 0, 20, 0, 18, 4, 3, 5, 3, 6, 3, 8, 4, 8, 5, 8, 6, 8, 7, 4, 1, 5, 1, // signatures
	0, 0x33, 0, 38, 0, 36, 0, 0x1d, 0, 32, 9, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
	0, 0x2d, 0, 2, 1, 1, // sessions, which nobody uses here
	0, 0x17, 0, 0,
};

#define MANY 40 // the server takes 64 at a time

// Any TLS record counts, also one that says no, and so does the end of the connection: the server does that itself. If it hangs, the kernel
// still takes the connection, but then nothing comes. The certificate does not matter.
static int answers(const char *address, int port)
{
	struct sockaddr_in four = {.sin_family = AF_INET, .sin_port = htons(port)};
	struct sockaddr_in6 six = {.sin6_family = AF_INET6, .sin6_port = htons(port)};
	int is_six = strchr(address, ':') != NULL;
	if (strcmp(address, "0.0.0.0") == 0)
		address = "127.0.0.1";
	else if (strcmp(address, "::") == 0)
		address = "::1";
	if (inet_pton(is_six ? AF_INET6 : AF_INET, address, is_six ? (void *)&six.sin6_addr : (void *)&four.sin_addr) != 1)
		return 0;
	int fd = socket(is_six ? AF_INET6 : AF_INET, SOCK_STREAM | SOCK_CLOEXEC, 0);
	struct timeval limit = {.tv_sec = 30};
	unsigned char kind;
	int good = 0;
	if (fd >= 0 && setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &limit, sizeof limit) == 0 && setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &limit, sizeof limit) == 0 &&
		connect(fd, is_six ? (struct sockaddr *)&six : (struct sockaddr *)&four, is_six ? sizeof six : sizeof four) == 0 &&
		send(fd, HELLO, sizeof HELLO, MSG_NOSIGNAL) == sizeof HELLO) {
		ssize_t got = recv(fd, &kind, 1, 0);
		good = got == 0 || (got < 0 && errno == ECONNRESET) || (got == 1 && (kind == 0x16 || kind == 0x15));
	}
	if (fd >= 0)
		close(fd);
	return good;
}

// Whether the server writes an update. That can take long, and nothing may end it.
static int installs(void)
{
	DIR *all = opendir("/proc");
	struct dirent *one;
	int found = 0;
	while (all != NULL && !found && (one = readdir(all)) != NULL) {
		char path[300], line[256];
		if (*one->d_name < '0' || *one->d_name > '9')
			continue;
		snprintf(path, sizeof path, "/proc/%s/cmdline", one->d_name);
		int size = read_text(path, line, sizeof line);
		char *role = line + strlen(line) + 1;
		found = role + 12 <= line + size && memcmp(role, "role\0update", 12) == 0;
	}
	if (all != NULL)
		closedir(all);
	return found;
}

// server-run writes it while a server runs: its process, address and port.
#define SERVER "/run/gluur-server"
#define NOTE "/var/lib/gluur/server-hung"
#define LOST "/run/gluur-state-lost"
#define HUNG 600
#define RESTART 3

// Only one restart: with the note there is no second one, and without a note there is none at all.
static int may_restart(void)
{
	static const char text[] = "The server did not answer, so the device restarted. This file goes when the server has answered for a while.\n";
	if (access(LOST, F_OK) == 0)
		return 0;
	int fd = open(NOTE, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0644), folder = open("/var/lib/gluur", O_RDONLY | O_DIRECTORY | O_CLOEXEC);
	return fd >= 0 && folder >= 0 && write(fd, text, sizeof text - 1) == sizeof text - 1 && fsync(fd) == 0 && fsync(folder) == 0;
}

// Ends with RESTART when the server runs but has not answered for `hung` seconds. A process of its own, because it can wait for the card
// or the server while the guard goes on. In doubt the server counts as good.
static void watch(long hung)
{
	long fine = uptime(), since = 0;
	int before = 0, told = 0;
	if (access(NOTE, F_OK) == 0)
		say("gluur: the device restarted because the server did not answer");
	for (;; sleep(hung / 10)) {
		char text[512], address[64], path[64], state = 0;
		int pid, port;
		while (waitpid(-1, NULL, WNOHANG) > 0)
			;
		if (read_text(SERVER, text, sizeof text) > 0 && sscanf(text, "%d %63s %d", &pid, address, &port) == 3) {
			snprintf(path, sizeof path, "/proc/%d/stat", pid);
			char *end = read_text(path, text, sizeof text) > 0 ? strrchr(text, ')') : NULL;
			state = end != NULL && end[1] == ' ' ? end[2] : 0;
		}
		// Somebody stopped it, server-run waits before it starts it again, it is new, or somebody looks at it with a debugger.
		if (state == 0 || strchr("ZXTt", state) != NULL || pid != before) {
			before = state != 0 ? pid : 0;
			fine = uptime();
			since = 0;
			continue;
		}
		if (answers(address, port)) {
			fine = uptime();
			since = since != 0 ? since : fine;
			told = 0;
			if (fine - since >= 3 * hung && access(NOTE, F_OK) == 0)
				unlink(NOTE);
			continue;
		}
		since = 0;
		if (connections(port) > MANY || installs())
			fine = uptime();
		if (uptime() - fine < hung)
			continue;
		if (may_restart()) {
			say("gluur: the server runs but does not answer, so the device restarts");
			sleep(1);
			_exit(RESTART);
		}
		if (!told)
			say("gluur: the server runs but does not answer; the device restarted for that already, or cannot make a note of it");
		told = 1;
	}
}

// Runs from the first moment, outside of all services, and is the only program that has the hardware watchdog. It opens it as soon as it is
// there, and feeds it. With Linux 7 the watchdog runs from the first instruction on, and the kernel feeds it only for 180 seconds if no program
// opens it. When this program hangs or the kernel does, the device restarts.
//
// It restarts the device itself, in order, and by force three minutes later, and then it stops feeding:
// - On a trial, if neither the server nor the mark says after 15 minutes that this system stays. The boot loader has cleared the mark, so
//   the other system starts then.
// - Otherwise, if the server hangs, see watch(). Not if somebody stopped it, and not twice.
// The same three minutes count when somebody else restarts the device: init makes ENDS first.
#define STEP 5
#define TRIAL 900
#define PATIENCE 180
#define ENDS "/run/gluur-ends"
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
	long limit = TRIAL, hung = HUNG, asked = 0;
	pid_t watcher = 0;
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
				if (word(line, "gluur.hung=", value, sizeof value) && atol(value) >= 10)
					hung = atol(value); // for tests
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
		if (asked == 0 && access(ENDS, F_OK) == 0)
			asked = uptime();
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
				say("gluur: the server of this system did not say that it runs, back to the one before");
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
		if (known && !trial && watcher <= 0 && asked == 0 && (watcher = fork()) == 0) {
			prctl(PR_SET_PDEATHSIG, SIGKILL);
			// The next guard must get both when this one ends.
			close(lock);
			if (dog >= 0)
				close(dog);
			watch(hung);
		}
		int status;
		for (pid_t one; (one = waitpid(-1, &status, WNOHANG)) > 0;)
			if (one == watcher) {
				watcher = 0;
				if (WIFEXITED(status) && WEXITSTATUS(status) == RESTART && asked == 0) {
					asked = uptime();
					kill(1, SIGTERM);
				}
			}
		sleep(STEP);
	}
}

int main(int argc, char **argv)
{
	const char *what = argc > 1 ? argv[1] : "";
	if (strcmp(what, "guard") == 0 && argc == 2)
		guard();
	if (strcmp(what, "answers") == 0 && argc == 4)
		return answers(argv[2], atoi(argv[3])) ? 0 : connections(atoi(argv[3])) > MANY ? 3 : 1;
	int marks = strcmp(what, "mark") == 0, links = strcmp(what, "link") == 0 && argc == 5;
	int idles = strcmp(what, "idle") == 0;
	int fd = open(disk(), ((marks || idles) && argc == 2 ? O_RDONLY : O_RDWR) | O_CLOEXEC);
	if (marks && argc == 2) {
		if (fd < 0)
			die(disk());
		struct mark m = read_mark(fd, NULL);
		if (m.kept == 0) {
			puts("0 - -");
			return 1;
		}
		printf("%u %c %s\n", m.n, m.kept, ONCE[m.once]);
	} else if (marks && argc == 4 && (strcmp(argv[2], "a") == 0 || strcmp(argv[2], "b") == 0) && (strcmp(argv[3], "yes") == 0 || strcmp(argv[3], "no") == 0)) {
		if (fd < 0)
			die(disk());
		write_mark(fd, *argv[2], *argv[3] == 'y');
	} else if (idles && (argc == 2 || (argc == 3 && (minutes(argv[2]) >= 0 || strcmp(argv[2], "default") == 0)))) {
		if (fd < 0)
			die(disk());
		struct mark m = read_mark(fd, NULL);
		if (m.kept == 0)
			return 1;
		// Only what differs is written. The rest of the mark stays as it is.
		if (argc == 2 && m.idle >= 0)
			printf("%d\n", m.idle);
		else if (argc == 3 && m.idle != minutes(argv[2])) {
			m.idle = minutes(argv[2]);
			store(fd, m);
		}
	} else if (strcmp(what, "drive") == 0 && argc == 2) {
		if (fd < 0)
			die(disk());
		// Not instead of a system that is to start once, and not into an update.
		struct mark m = read_mark(fd, NULL);
		if (m.kept == 0 || m.once == 1 || installs())
			return 1;
		m.once = 2;
		m.tried = 0;
		store(fd, m);
	} else if (strcmp(what, "seen") == 0 && argc == 3 && (strcmp(argv[2], "a") == 0 || strcmp(argv[2], "b") == 0)) {
		if (fd < 0)
			die(disk());
		// The same choice as before, whatever a power cut leaves: the copy that counts stays until the new one is complete.
		struct mark m = read_mark(fd, NULL);
		if (m.tried && m.kept == *argv[2])
			write_mark(fd, m.kept, 0);
	} else if (links && (atoi(argv[2]) == 8 || atoi(argv[2]) == 9) && atoll(argv[3]) > EXTENDED && atoll(argv[4]) > 0 && atoll(argv[3]) + atoll(argv[4]) <= UINT32_MAX) {
		if (fd < 0)
			die(disk());
		link_partition(fd, atoi(argv[2]), strtoul(argv[3], NULL, 10), strtoul(argv[4], NULL, 10));
	} else {
		fprintf(stderr, "usage: gluur-card mark [a|b yes|no] | idle [MINUTES] | drive | seen a|b | link 8|9 START COUNT | guard | answers ADDRESS PORT\n");
		return 2;
	}
	return 0;
}
