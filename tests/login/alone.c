// SPDX-License-Identifier: BSD-3-Clause
// A user namespace without help from root has one user and one group. sshd wants to
// change its groups, so this says yes and does nothing.
#include <stddef.h>
#include <sys/types.h>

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
