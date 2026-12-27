// SPDX-License-Identifier: GPL-3.0-only
// gluur-firewall UID: this user may only send to UDP port 53 and TCP port 443, over IPv4 and IPv6. Everybody else is left alone.
//
// It gives the kernel one table of nftables, all or nothing. Alpine's nft would need four more packages. The same as nft would say it:
//
//   table inet gluur { chain out { type filter hook output priority 0; policy accept;
//       meta skuid UID meta l4proto udp th dport 53 accept
//       meta skuid UID meta l4proto tcp th dport 443 accept
//       meta skuid UID drop } }
//
// Packets that the kernel sends by itself belong to nobody, so each rule has to name the user.
// A program that breaks this rule gets the error EPERM at once.
#include <arpa/inet.h>
#include <errno.h>
#include <linux/netfilter.h>
#include <linux/netfilter/nf_tables.h>
#include <linux/netfilter/nfnetlink.h>
#include <linux/netlink.h>
#include <netinet/in.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <unistd.h>

static unsigned char buffer[4096] __attribute__((aligned(8)));
static size_t used;
static uint32_t sequence;

static void *grow(size_t size)
{
	if (used + size + 8 > sizeof buffer)
		abort();
	void *at = buffer + used;
	used = (used + size + 3) & ~(size_t)3;
	return at;
}

static struct nlmsghdr *message(int type, int flags, int family)
{
	struct nlmsghdr *h = grow(sizeof *h + sizeof(struct nfgenmsg));
	h->nlmsg_type = type;
	h->nlmsg_flags = NLM_F_REQUEST | flags;
	h->nlmsg_seq = ++sequence;
	struct nfgenmsg *g = NLMSG_DATA(h);
	g->nfgen_family = family;
	g->version = NFNETLINK_V0;
	g->res_id = type == NFNL_MSG_BATCH_BEGIN || type == NFNL_MSG_BATCH_END ? htons(NFNL_SUBSYS_NFTABLES) : 0;
	return h;
}
#define NFT(type) (NFNL_SUBSYS_NFTABLES << 8 | (type))

static void end(struct nlmsghdr *h) { h->nlmsg_len = buffer + used - (unsigned char *)h; }

static void put(int type, const void *data, size_t size)
{
	struct nlattr *a = grow(NLA_HDRLEN + size);
	a->nla_type = type;
	a->nla_len = NLA_HDRLEN + size;
	memcpy((unsigned char *)a + NLA_HDRLEN, data, size);
}
static void text(int type, const char *s) { put(type, s, strlen(s) + 1); }
static void number(int type, uint32_t value)
{
	value = htonl(value);
	put(type, &value, 4);
}
static struct nlattr *nest(int type)
{
	struct nlattr *a = grow(NLA_HDRLEN);
	a->nla_type = type | NLA_F_NESTED;
	return a;
}
static void close_nest(struct nlattr *a) { a->nla_len = buffer + used - (unsigned char *)a; }

static struct nlattr *outer, *inner;
static void begin_expression(const char *name)
{
	outer = nest(NFTA_LIST_ELEM);
	text(NFTA_EXPR_NAME, name);
	inner = nest(NFTA_EXPR_DATA);
}
static void end_expression(void)
{
	close_nest(inner);
	close_nest(outer);
}

static void load_meta(int key)
{
	begin_expression("meta");
	number(NFTA_META_KEY, key);
	number(NFTA_META_DREG, NFT_REG_1);
	end_expression();
}
static void compare(int how, const void *data, size_t size)
{
	begin_expression("cmp");
	number(NFTA_CMP_SREG, NFT_REG_1);
	number(NFTA_CMP_OP, how);
	struct nlattr *d = nest(NFTA_CMP_DATA);
	put(NFTA_DATA_VALUE, data, size);
	close_nest(d);
	end_expression();
}
static void load_port(void)
{
	begin_expression("payload");
	number(NFTA_PAYLOAD_DREG, NFT_REG_1);
	number(NFTA_PAYLOAD_BASE, NFT_PAYLOAD_TRANSPORT_HEADER);
	number(NFTA_PAYLOAD_OFFSET, 2);
	number(NFTA_PAYLOAD_LEN, 2);
	end_expression();
}
static void verdict(int what)
{
	begin_expression("immediate");
	number(NFTA_IMMEDIATE_DREG, NFT_REG_VERDICT);
	struct nlattr *d = nest(NFTA_IMMEDIATE_DATA), *v = nest(NFTA_DATA_VERDICT);
	number(NFTA_VERDICT_CODE, what);
	close_nest(v);
	close_nest(d);
	end_expression();
}

static uint32_t uid;
static struct nlmsghdr *rule;
static struct nlattr *list;
static void begin_rule(void)
{
	rule = message(NFT(NFT_MSG_NEWRULE), NLM_F_CREATE | NLM_F_APPEND | NLM_F_ACK, NFPROTO_INET);
	text(NFTA_RULE_TABLE, "gluur");
	text(NFTA_RULE_CHAIN, "out");
	list = nest(NFTA_RULE_EXPRESSIONS);
	load_meta(NFT_META_SKUID);
	compare(NFT_CMP_EQ, &uid, 4); // in the order of this machine
}
static void end_rule(void)
{
	close_nest(list);
	end(rule);
}

static void allow(uint8_t protocol, uint16_t port)
{
	port = htons(port);
	begin_rule();
	load_meta(NFT_META_L4PROTO);
	compare(NFT_CMP_EQ, &protocol, 1);
	load_port();
	compare(NFT_CMP_EQ, &port, 2);
	verdict(NF_ACCEPT);
	end_rule();
}

static void table(int type, int flags)
{
	struct nlmsghdr *h = message(NFT(type), flags | NLM_F_ACK, NFPROTO_INET);
	text(NFTA_TABLE_NAME, "gluur");
	end(h);
}

int main(int argc, char **argv)
{
	char *last = NULL;
	unsigned long user = argc == 2 ? strtoul(argv[1], &last, 10) : 0;
	if (user == 0 || user > 65535 || *last != 0) {
		fprintf(stderr, "usage: gluur-firewall UID\n");
		return 2;
	}
	uid = user;
	end(message(NFNL_MSG_BATCH_BEGIN, 0, AF_UNSPEC));
	// Made if it is not there, removed with all in it, and made again
	table(NFT_MSG_NEWTABLE, NLM_F_CREATE);
	table(NFT_MSG_DELTABLE, 0);
	table(NFT_MSG_NEWTABLE, NLM_F_CREATE);
	struct nlmsghdr *chain = message(NFT(NFT_MSG_NEWCHAIN), NLM_F_CREATE | NLM_F_ACK, NFPROTO_INET);
	text(NFTA_CHAIN_TABLE, "gluur");
	text(NFTA_CHAIN_NAME, "out");
	struct nlattr *hook = nest(NFTA_CHAIN_HOOK);
	number(NFTA_HOOK_HOOKNUM, NF_INET_LOCAL_OUT);
	number(NFTA_HOOK_PRIORITY, 0);
	close_nest(hook);
	text(NFTA_CHAIN_TYPE, "filter");
	end(chain);

	allow(IPPROTO_UDP, 53);
	allow(IPPROTO_TCP, 443);
	begin_rule();
	verdict(NF_DROP);
	end_rule();
	end(message(NFNL_MSG_BATCH_END, 0, AF_UNSPEC));

	struct sockaddr_nl kernel = {.nl_family = AF_NETLINK};
	int fd = socket(AF_NETLINK, SOCK_RAW | SOCK_CLOEXEC, NETLINK_NETFILTER);
	struct timeval limit = {.tv_sec = 5};
	if (fd < 0 || setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &limit, sizeof limit) != 0 ||
		sendto(fd, buffer, used, 0, (struct sockaddr *)&kernel, sizeof kernel) != (ssize_t)used) {
		perror("gluur-firewall");
		return 1;
	}
	// One answer for each of the 7 messages between the first and the last
	for (int answers = 0; answers < 7;) {
		static unsigned char in[8192] __attribute__((aligned(8)));
		ssize_t size = recv(fd, in, sizeof in, 0);
		if (size <= 0) {
			perror("gluur-firewall: no answer");
			return 1;
		}
		for (struct nlmsghdr *h = (struct nlmsghdr *)in; NLMSG_OK(h, (size_t)size); h = NLMSG_NEXT(h, size)) {
			if (h->nlmsg_type != NLMSG_ERROR)
				continue;
			int error = -((struct nlmsgerr *)NLMSG_DATA(h))->error;
			if (error != 0) {
				fprintf(stderr, "gluur-firewall: message %u: %s\n", h->nlmsg_seq, strerror(error));
				return 1;
			}
			answers++;
		}
	}
	return 0;
}
