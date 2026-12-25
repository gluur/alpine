// The small part of MaixCDK that kvm_system uses, written for a plain Linux
// system. SPDX-License-Identifier: GPL-3.0-only
//
// Names, return values and message formats follow MaixCDK 2bfcbdb
// (components/basic, components/peripheral), so that the kvm_system sources
// need no changes for it.
#pragma once

#include <signal.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include <map>
#include <string>

#include "maix_time.hpp"

namespace maix {

namespace err {
// Only the codes in use, with MaixCDK's numbers.
enum Err { ERR_NONE = 0, ERR_NOT_PERMIT = 7, ERR_IO = 14 };
} // namespace err

namespace log {
void info(const char *fmt, ...) __attribute__((format(printf, 1, 2)));
void error(const char *fmt, ...) __attribute__((format(printf, 1, 2)));
} // namespace log

namespace app {
void set_exit_flag(bool exit);
} // namespace app

namespace sys {
// IPv4 address per interface, without "lo".
std::map<std::string, std::string> ip_address();
} // namespace sys

} // namespace maix
