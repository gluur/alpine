# SPDX-License-Identifier: BSD-3-Clause
"""A serial line for run.sh: serial.py NAME FIFO SEEN. NAME gets the path of the terminal for the device. What comes into FIFO is typed, and
what the device writes goes to the file SEEN."""
import os
import pty
import select
import sys

name, fifo, seen = sys.argv[1:]
master, slave = pty.openpty()
with open(name + ".new", "w") as f:
    f.write(os.ttyname(slave))
os.rename(name + ".new", name)
# Open for both, so that it stays open. The end for the device stays open here, too.
typed = os.open(fifo, os.O_RDWR)
with open(seen, "wb", buffering=0) as out:
    while True:
        for f in select.select([master, typed], [], [])[0]:
            data = os.read(f, 4096)
            if f == master:
                out.write(data)
            else:
                os.write(master, data)
