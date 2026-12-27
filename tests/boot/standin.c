// SPDX-License-Identifier: BSD-3-Clause
// Stands in for the server: notes in /order that it was started and stopped.
#include <signal.h>
#include <stdio.h>
#include <string.h>

int main(int argc, char **argv)
{
	(void)argc;
	const char *name = strrchr(argv[0], '/') + 1;
	sigset_t set;
	int sig;
	sigemptyset(&set);
	sigaddset(&set, SIGINT);
	sigaddset(&set, SIGTERM);
	sigprocmask(SIG_BLOCK, &set, NULL);

	FILE *f = fopen("/order", "a");
	fprintf(f, "start %s\n", name);
	fclose(f);
	printf("hello from %s\n", name);
	fflush(stdout);

	sigwait(&set, &sig);
	f = fopen("/order", "a");
	fprintf(f, "stop %s signal=%d\n", name, sig);
	fclose(f);
	return 0;
}
