// SPDX-License-Identifier: BSD-3-Clause
// Stands in for the server, only in tests.
//   standin tls PORT      gives each connection the head of a TLS record
//   standin ends PORT     ends each connection at once
//   standin other PORT    answers, but not with TLS
//   standin hangs PORT    takes no connection, only the kernel does
//   standin deaf          has no port
//   standin role update   looks like the part of the server that installs
//   standin open PORT N   opens N connections and keeps them
#include <arpa/inet.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <unistd.h>

int main(int argc, char **argv)
{
	struct sockaddr_in at = {.sin_family = AF_INET, .sin_addr.s_addr = htonl(INADDR_LOOPBACK), .sin_port = htons(argc > 2 ? atoi(argv[2]) : 0)};
	const char *mode = argc > 1 ? argv[1] : "";
	int one = 1;
	if (strcmp(mode, "open") == 0 && argc == 4) {
		for (int i = atoi(argv[3]); i > 0; i--)
			if (connect(socket(AF_INET, SOCK_STREAM, 0), (struct sockaddr *)&at, sizeof at) != 0)
				return 1;
		for (;;)
			pause();
	}
	if (strcmp(mode, "deaf") == 0 || strcmp(mode, "role") == 0)
		for (;;)
			pause();
	int fd = socket(AF_INET, SOCK_STREAM, 0);
	setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, sizeof one);
	if (bind(fd, (struct sockaddr *)&at, sizeof at) != 0 || listen(fd, 128) != 0)
		return 1;
	while (strcmp(mode, "hangs") == 0)
		pause();
	for (;;) {
		int c = accept(fd, NULL, NULL);
		char hello[512];
		if (strcmp(mode, "ends") != 0 && read(c, hello, sizeof hello) > 0)
			(void)!write(c, strcmp(mode, "tls") == 0 ? "\x16\x03\x03\0\2" : "HTTP/", 5);
		close(c);
	}
}
