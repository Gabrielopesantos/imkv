#!/usr/bin/env python3
"""CLI client for the imkv server.

Usage:
  python send.py [--host HOST] [--port PORT] [--verbose] ping
  python send.py [--host HOST] [--port PORT] [--verbose] get <key>
  python send.py [--host HOST] [--port PORT] [--verbose] put <key> <value>
  python send.py [--host HOST] [--port PORT] [--verbose] delete <key>
"""

import argparse
import hashlib
import socket
import struct
import sys


def send_msg(sock: socket.socket, text: str, verbose: bool = False) -> None:
    if verbose:
        print(f">>> {text!r}")
    payload = text.encode()
    sock.sendall(struct.pack("<I", len(payload)) + payload)


def recv_msg(sock: socket.socket, verbose: bool = False) -> str:
    header = _recv_exact(sock, 4)
    length = struct.unpack("<I", header)[0]
    text = _recv_exact(sock, length).decode()
    if verbose:
        print(f"<<< {text!r}")
    return text


def _recv_exact(sock: socket.socket, n: int) -> bytes:
    buf = b""
    while len(buf) < n:
        chunk = sock.recv(n - len(buf))
        if not chunk:
            raise ConnectionError("Server closed connection unexpectedly")
        buf += chunk
    return buf


def _leading_zero_bits(digest: bytes) -> int:
    leading = 0
    for byte in digest:
        if byte == 0:
            leading += 8
        else:
            leading += 8 - byte.bit_length()  # clz for a non-zero u8
            break
    return leading


def solve_pow(nonce: str, difficulty: int) -> str:
    counter = 0
    while True:
        digest = hashlib.sha256(f"{nonce}:{counter}".encode()).digest()
        if _leading_zero_bits(digest) >= difficulty:
            return str(counter)
        counter += 1


def handshake(sock: socket.socket, verbose: bool = False) -> None:
    send_msg(sock, "CONNECT\r\n", verbose)
    challenge = recv_msg(sock, verbose)
    if not challenge.startswith("CHALLENGE\r\n"):
        raise RuntimeError(f"Expected CHALLENGE, got: {challenge!r}")

    payload = challenge[len("CHALLENGE\r\n") :]
    difficulty_str, nonce = payload.split(" ", 1)
    difficulty = int(difficulty_str)

    counter = solve_pow(nonce, difficulty)
    send_msg(sock, f"POW\r\n{counter}", verbose)

    ok = recv_msg(sock, verbose)
    if not ok.startswith("OK"):
        raise RuntimeError(f"Expected OK after POW, got: {ok!r}")


COMMANDS = {
    "ping": lambda a: "PING\r\n",
    "get": lambda a: f"GET\r\n{a.key}",
    "delete": lambda a: f"DELETE\r\n{a.key}",
    "put": lambda a: f"PUT\r\n{a.key} {a.value}",
}


def run(args: argparse.Namespace) -> int:
    host, port, verbose = args.host, args.port, args.verbose
    try:
        with socket.create_connection((host, port)) as sock:
            handshake(sock, verbose)
            send_msg(sock, COMMANDS[args.command](args), verbose)
            response = recv_msg(sock, verbose)
    except ConnectionRefusedError:
        print(
            f"Connection refused - is the server running on {host}:{port}?",
            file=sys.stderr,
        )
        return 1
    except Exception as e:
        print(f"Error: {e}", file=sys.stderr)
        return 1

    # Strip the command prefix and print just the payload
    if "\r\n" in response:
        cmd_part, _, payload = response.partition("\r\n")
        if payload:
            print(payload)
        else:
            print(cmd_part)
    else:
        print(response)

    return 0


def parse_args(argv: list[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="CLI client for the imkv server.")
    parser.add_argument("--host", default="127.0.0.1", help="server host (default: 127.0.0.1)")
    parser.add_argument("--port", type=int, default=8282, help="server port (default: 8282)")
    parser.add_argument("--verbose", action="store_true", help="print raw frames")
    sub = parser.add_subparsers(dest="command", required=True)
    sub.add_parser("ping")
    sub.add_parser("get").add_argument("key")
    sub.add_parser("delete").add_argument("key")
    put = sub.add_parser("put")
    put.add_argument("key")
    put.add_argument("value")
    return parser.parse_args(argv)


def main() -> int:
    return run(parse_args(sys.argv[1:]))


if __name__ == "__main__":
    sys.exit(main())
