// SPDX-License-Identifier: GPL-3.0-only
#include "maix_basic.hpp"

#include <arpa/inet.h>
#include <ifaddrs.h>
#include <netinet/in.h>
#include <stdarg.h>
#include <time.h>

namespace maix {

namespace log {

static void print(const char *prefix, const char *fmt, va_list args)
{
	flockfile(stdout);
	fputs(prefix, stdout);
	vprintf(fmt, args);
	putchar('\n');
	funlockfile(stdout);
}

void info(const char *fmt, ...)
{
	va_list args;
	va_start(args, fmt);
	print("-- [I] ", fmt, args);
	va_end(args);
}

void error(const char *fmt, ...)
{
	va_list args;
	va_start(args, fmt);
	print("-- [E] ", fmt, args);
	va_end(args);
}

} // namespace log

namespace app {
static volatile sig_atomic_t should_exit;
void set_exit_flag(bool exit) { should_exit = exit; }
} // namespace app

namespace time {

static uint64_t clock_ms(clockid_t clock)
{
	struct timespec ts;
	clock_gettime(clock, &ts);
	return (uint64_t)ts.tv_sec * 1000 + ts.tv_nsec / 1000000;
}

uint64_t time_ms() { return clock_ms(CLOCK_REALTIME); }
uint64_t ticks_ms() { return clock_ms(CLOCK_MONOTONIC); }

void sleep_ms(uint64_t ms)
{
	struct timespec ts;
	ts.tv_sec = ms / 1000;
	ts.tv_nsec = (ms % 1000) * 1000000;
	nanosleep(&ts, NULL);
}

} // namespace time

namespace sys {

std::map<std::string, std::string> ip_address()
{
	std::map<std::string, std::string> ips;
	struct ifaddrs *list;
	if (getifaddrs(&list) == -1) {
		log::error("getifaddrs failed");
		return ips;
	}
	for (struct ifaddrs *ifa = list; ifa != NULL; ifa = ifa->ifa_next) {
		if (ifa->ifa_addr == NULL || ifa->ifa_addr->sa_family != AF_INET ||
			strcmp(ifa->ifa_name, "lo") == 0)
			continue;
		char host[INET_ADDRSTRLEN];
		const struct sockaddr_in *addr = (const struct sockaddr_in *)ifa->ifa_addr;
		if (inet_ntop(AF_INET, &addr->sin_addr, host, sizeof(host)) != NULL)
			ips[ifa->ifa_name] = host;
	}
	freeifaddrs(list);
	return ips;
}

} // namespace sys

} // namespace maix
