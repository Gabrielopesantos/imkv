#!/usr/bin/env python3
"""CLI client for the imkv server.

Usage:
  python send.py [--verbose] ping
  python send.py [--verbose] get <key>
  python send.py [--verbose] put <key> <value>
  python send.py [--verbose] delete <key>
"""

import hashlib
import socket
import struct
import sys

HOST = "127.0.0.1"
PORT = 8282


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


def run(command: str, args: list[str], verbose: bool = False) -> int:
    commands = {
        "ping": (0, 0, lambda _: "PING\r\n"),
        "get": (1, 1, lambda a: f"GET\r\n{a[0]}"),
        "delete": (1, 1, lambda a: f"DELETE\r\n{a[0]}"),
        "put": (2, 2, lambda a: f"PUT\r\n{a[0]} {a[1]}"),
    }

    if command not in commands:
        print(f"Unknown command: {command!r}", file=sys.stderr)
        print(f"Available commands: {', '.join(commands)}", file=sys.stderr)
        return 1

    min_args, max_args, build_msg = commands[command]
    if not (min_args <= len(args) <= max_args):
        expected = f"{min_args}" if min_args == max_args else f"{min_args}-{max_args}"
        print(
            f"'{command}' expects {expected} argument(s), got {len(args)}",
            file=sys.stderr,
        )
        return 1

    try:
        with socket.create_connection((HOST, PORT)) as sock:
            handshake(sock, verbose)
            send_msg(sock, build_msg(args), verbose)
            response = recv_msg(sock, verbose)
    except ConnectionRefusedError:
        print(
            f"Connection refused - is the server running on {HOST}:{PORT}?",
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


def main() -> int:
    argv = sys.argv[1:]
    verbose = "--verbose" in argv
    if verbose:
        argv = [a for a in argv if a != "--verbose"]

    if not argv:
        print(__doc__.strip(), file=sys.stderr)
        return 1

    command = argv[0].lower()
    args = argv[1:]
    return run(command, args, verbose)


if __name__ == "__main__":
    sys.exit(main())
