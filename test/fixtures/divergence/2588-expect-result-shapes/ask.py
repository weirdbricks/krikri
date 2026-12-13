#!/usr/bin/env python3
import sys
import time

mode = sys.argv[1] if len(sys.argv) > 1 else "one"

if mode == "two":
    # Both prompts in one write: pexpect answers the second from its
    # already-buffered text, without waiting for more input.
    sys.stdout.write("Q0: Q1: ")
    sys.stdout.flush()
    sys.stdin.readline()
    sys.stdin.readline()
    sys.stdout.write("done\n")
elif mode == "never":
    sys.stdout.write("Waiting: ")
    sys.stdout.flush()
    time.sleep(30)
else:
    sys.stdout.write("Password: ")
    sys.stdout.flush()
    line = sys.stdin.readline()
    sys.stdout.write("got:%s" % line)
    sys.stdout.write("Done\n")
    if mode == "fail":
        sys.exit(3)
