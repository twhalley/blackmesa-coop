#!/usr/bin/env python3
"""Is the game server answering?

Sends the first packet of the join handshake (what a game client sends on
"connect") and waits for the server's reply. This works when the server is
unlisted: an unlisted server ignores server-browser queries, but it has to
answer this or nobody could join.

Exit status 0 if the server answered, 1 if not.
"""
import argparse
import os
import socket
import sys

HEADER = b"\xff\xff\xff\xff"


def own_address():
    """The address this machine uses for outgoing traffic. srcds does not
    answer on 127.0.0.1, so the default target is the machine's own address.
    No packet is sent: connecting a UDP socket only picks a route."""
    probe = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    try:
        probe.connect(("192.0.2.1", 9))
        return probe.getsockname()[0]
    except OSError:
        return "127.0.0.1"
    finally:
        probe.close()


def ping(host, port, timeout):
    """Returns None for no answer, otherwise True/False for VAC on/off."""
    mine = os.urandom(4)
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    sock.settimeout(timeout)
    try:
        sock.sendto(HEADER + b"q" + mine + b"0000000000\x00", (host, port))
        while True:
            data, _ = sock.recvfrom(2048)
            # header, 'A', 4 bytes magic, 4 bytes server challenge, then our
            # own 4 bytes echoed back: proof the reply is to this request.
            if data[:5] == HEADER + b"A" and data[13:17] == mine:
                return len(data) > 31 and data[31] == 1
    except OSError:
        return None
    finally:
        sock.close()


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--host", default=None, help="default: this machine's own address")
    parser.add_argument("--port", type=int, default=27015)
    parser.add_argument("--timeout", type=float, default=3.0)
    parser.add_argument("--quiet", action="store_true")
    args = parser.parse_args()
    host = args.host or own_address()

    secure = ping(host, args.port, args.timeout)
    if secure is None:
        if not args.quiet:
            print(f"no answer from {host}:{args.port}")
        return 1
    if not args.quiet:
        print(f"{host}:{args.port} is answering (VAC {'on' if secure else 'off'})")
    return 0


if __name__ == "__main__":
    sys.exit(main())
