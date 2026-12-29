// SPDX-License-Identifier: BSD-3-Clause
// In a user namespace nobody may set the clock. This notes what ntpd wants to set and says yes. There is only one user and one group, too.
#include <stdio.h>
#include <sys/time.h>
#include <sys/timex.h>
#include <sys/types.h>
#include <time.h>

int settimeofday(const struct timeval *t, const struct timezone *z)
{
	(void)z;
	FILE *f = fopen("/set", "a");
	if (f != NULL) {
		fprintf(f, "%lld\n", (long long)t->tv_sec);
		fclose(f);
	}
	return 0;
}

int clock_settime(clockid_t id, const struct timespec *t)
{
	(void)id;
	struct timeval v = {t->tv_sec, 0};
	return settimeofday(&v, NULL);
}

int adjtimex(struct timex *t)
{
	(void)t;
	return 0;
}

int setgroups(size_t n, const gid_t *list)
{
	(void)n, (void)list;
	return 0;
}

int initgroups(const char *user, gid_t group)
{
	(void)user, (void)group;
	return 0;
}
