// SPDX-License-Identifier: GPL-3.0-only
// Stands in for the Rust server, only in tests: "gluur run" starts the roles
// web and net, which end when it is gone. What it does is in the file /mode:
//   ends      ends at once
//   no-net    has no net role
//   stubborn  its roles stay until they are killed
#include <signal.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

static int mode(const char *want) {
	char is[20] = "";
	FILE *f = fopen("/mode", "r");
	if (f) {
		if (!fgets(is, sizeof is, f)) is[0] = 0;
		fclose(f);
	}
	return strncmp(is, want, strlen(want)) == 0;
}

int main(int argc, char **argv) {
	if (argc > 2 && !strcmp(argv[1], "role")) {
		char b;
		if (mode("stubborn")) for (;;) pause();
		while (read(0, &b, 1) > 0) {}
		return 0;
	}
	FILE *f = fopen("/runs", "a");
	for (int i = 1; i < argc; i++) fprintf(f, "%s%c", argv[i], i + 1 < argc ? ' ' : '\n');
	fclose(f);
	if (mode("ends")) return 1;
	int p[2];
	if (pipe(p)) return 1;
	const char *roles[] = {"web", "net"};
	for (int i = 0; i < (mode("no-net") ? 1 : 2); i++) {
		if (fork()) continue;
		dup2(p[0], 0);
		close(p[0]);
		close(p[1]);
		execl(argv[0], argv[0], "role", roles[i], "--board", "x", (char *)0);
		_exit(1);
	}
	for (;;) pause();
}
