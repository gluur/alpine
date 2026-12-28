#!/usr/bin/env python3
# SPDX-License-Identifier: BSD-3-Clause
"""A small time server: server.py ADDRESS SECONDS. Its clock is SECONDS before the one of this computer."""
import socket
import struct
import sys
import time

s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
s.bind((sys.argv[1], 123))
while True:
    asked, who = s.recvfrom(100)
    now = time.time() + float(sys.argv[2]) + 2208988800
    stamp = struct.pack(">II", int(now), int(now % 1 * 2 ** 32))
    s.sendto(struct.pack(">BBbbII4s", 0x24, 2, 6, -20, 0, 0, b"TEST") + stamp + asked[40:48] + stamp + stamp, who)
