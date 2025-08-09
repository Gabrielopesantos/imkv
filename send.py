import socket
import sys

def main() -> int:
    # Check if stdin is connected to a terminal (interactive mode)
    if sys.stdin.isatty():
        print("Please provide input via pipe or redirection")
        print("Example: echo 'PING' | python send.py")
        return 1

    # read stdin
    stdin = "".join(sys.stdin.readlines())
    if not stdin:
        print("Nothing to send...")
        return 0

    # prepend message size in bytes
    # in the format of a 4-byte unsigned integer in little-endian order
    size_bytes = len(stdin).to_bytes(4, 'little')
    msg = size_bytes + stdin.encode('utf-8')

    print(f"Sending message: {msg}")

    # connect to server
    sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    try:
        sock.connect(('127.0.0.1', 8282))
    except Exception as e:
        if isinstance(e, ConnectionAbortedError):
            print(f"Server refused connection, most likely not running: {e}")
        else:
            print(f"Unexpected error while connecting to server: {e}")
        return 1
    else:
        try:
            # send the message
            sock.sendall(msg)
        except Exception as e:
            print(f"Error sending message: {e}")
            return 1
        else:
            print("Message successfully sent")

        try:
            response_message = sock.recv(4096)
            if response_message:
                msg_len = int.from_bytes(response_message[:4], "little")
                payload = response_message[4:4+msg_len]
                decoded_payload = payload.decode("utf-8")
                print(f"Received response: '{decoded_payload}'")
            else:
                print("No response received from server.")
        except Exception as e:
            print(f"Error receiving response: {e}")
            return 1
        finally:
            sock.close()

    return 0


if __name__  == "__main__":
    sys.exit(main())
