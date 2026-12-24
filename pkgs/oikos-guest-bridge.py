import socket
import sys
import threading

LISTEN_HOST = "127.0.0.1"
LISTEN_PORT = 3128
HOST_CID = 2
HOST_PORT = 3128
BUFFER_SIZE = 65536


def open_host_connection(host_cid=HOST_CID, host_port=HOST_PORT):
    sock = socket.socket(socket.AF_VSOCK, socket.SOCK_STREAM)
    try:
        sock.connect((host_cid, host_port))
        return sock
    except BaseException:
        sock.close()
        raise


def pump(source, destination):
    try:
        while True:
            data = source.recv(BUFFER_SIZE)
            if not data:
                break
            destination.sendall(data)
    except OSError:
        pass
    finally:
        try:
            destination.shutdown(socket.SHUT_WR)
        except OSError:
            pass


def handle_client(client, connect_host=None):
    if connect_host is None:
        connect_host = open_host_connection
    try:
        host = connect_host()
    except OSError as exc:
        print("oikos-guest-bridge: vsock connect failed: " + str(exc), file=sys.stderr, flush=True)
        try:
            client.close()
        except OSError:
            pass
        return
    to_host = threading.Thread(target=pump, args=(client, host), daemon=True)
    to_client = threading.Thread(target=pump, args=(host, client), daemon=True)
    to_host.start()
    to_client.start()
    to_host.join()
    to_client.join()
    for sock in (client, host):
        try:
            sock.close()
        except OSError:
            pass


def make_listener(listen_host, listen_port):
    listener = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    listener.bind((listen_host, listen_port))
    listener.listen(64)
    return listener


def serve(listen_host=LISTEN_HOST, listen_port=LISTEN_PORT, host_cid=HOST_CID, host_port=HOST_PORT):
    listener = make_listener(listen_host, listen_port)

    def connect_host():
        return open_host_connection(host_cid, host_port)

    print(
        "oikos-guest-bridge: listening on "
        + listen_host
        + ":"
        + str(listen_port)
        + " host_cid="
        + str(host_cid)
        + " host_port="
        + str(host_port),
        flush=True,
    )
    try:
        while True:
            client, _addr = listener.accept()
            thread = threading.Thread(target=handle_client, args=(client, connect_host), daemon=True)
            thread.start()
    finally:
        listener.close()


def main(argv=None):
    args = list(sys.argv[1:] if argv is None else argv)
    try:
        listen_port = int(args[0]) if len(args) > 0 else LISTEN_PORT
        host_cid = int(args[1]) if len(args) > 1 else HOST_CID
        host_port = int(args[2]) if len(args) > 2 else HOST_PORT
    except ValueError as exc:
        print("oikos-guest-bridge: invalid argument: " + str(exc), file=sys.stderr, flush=True)
        return 2
    if not (1 <= listen_port <= 65535 and 1 <= host_port <= 65535 and 0 <= host_cid <= 4294967295):
        print("oikos-guest-bridge: port out of range", file=sys.stderr, flush=True)
        return 2
    try:
        serve(LISTEN_HOST, listen_port, host_cid, host_port)
    except KeyboardInterrupt:
        return 130
    except OSError as exc:
        print("oikos-guest-bridge: " + str(exc), file=sys.stderr, flush=True)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
