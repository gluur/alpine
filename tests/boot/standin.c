// SPDX-License-Identifier: GPL-3.0-only
// Stands in for the server and kvm_system: notes how it was started and
// stopped in /order.
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

int main(int argc, char **argv)
{
	(void)argc;
	const char *name = strrchr(argv[0], '/') + 1;
	char cwd[256];
	sigset_t set;
	int sig;
	sigemptyset(&set);
	sigaddset(&set, SIGINT);
	sigaddset(&set, SIGTERM);
	sigprocmask(SIG_BLOCK, &set, NULL);

	const char *hw = getenv("KVM_SRTP_HW"), *qp = getenv("KVM_H264_MINQP");
	FILE *f = fopen("/order", "a");
	fprintf(f, "start %s cwd=%s hw=%s qp=%s\n", name, getcwd(cwd, sizeof cwd), hw ? hw : "", qp ? qp : "");
	fclose(f);
	printf("hello from %s\n", name);
	fflush(stdout);

	sigwait(&set, &sig);
	f = fopen("/order", "a");
	fprintf(f, "stop %s signal=%d\n", name, sig);
	fclose(f);
	return 0;
}
