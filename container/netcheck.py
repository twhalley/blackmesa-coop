#!/usr/bin/env python3
"""Can this container open connections to private addresses?

Tries the default gateway (the router) and podman's alias for the host PC.
A connection that is refused still counts as reachable: the packet got there.

Exit status: 0 both blocked by the container's rules, 1 at least one
reachable, 2 could not tell.
"""
import errno
import socket
import struct
import sys

BLOCKED = {errno.EHOSTUNREACH, errno.ENETUNREACH, errno.EACCES, errno.EPERM}
HOST_ALIAS = "169.254.1.2"   # podman's address for the PC the container runs on


def gateway():
    with open("/proc/net/route") as routes:
        for line in routes.readlines()[1:]:
            fields = line.split()
            if fields[1] == "00000000" and int(fields[3], 16) & 2:
                return socket.inet_ntoa(struct.pack("<L", int(fields[2], 16)))
    return None


def probe(host, port):
    sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    sock.settimeout(2)
    try:
        sock.connect((host, port))
        return "reachable"
    except socket.timeout:
        return "no answer"
    except OSError as err:
        if err.errno in BLOCKED:
            return "blocked"
        if err.errno == errno.ECONNREFUSED:
            return "reachable"
        return "no answer"
    finally:
        sock.close()


def main():
    targets = [("this PC", HOST_ALIAS, 9)]
    router = gateway()
    if router:
        targets.insert(0, ("the router", router, 80))
    results = []
    for what, host, port in targets:
        result = probe(host, port)
        results.append(result)
        print(f"{what} ({host}): {result}")
    if "reachable" in results:
        return 1
    if all(r == "blocked" for r in results):
        return 0
    return 2


if __name__ == "__main__":
    sys.exit(main())
