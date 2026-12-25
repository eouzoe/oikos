import argparse
import ipaddress
import math
import time
import json
import os
import socket
import stat
import sys
import threading
from datetime import datetime, timezone

DEFAULT_PORT = 3128
BUFFER_SIZE = 65536
MAX_HEAD_BYTES = 65536
MAX_CONNECTIONS = 64
IDLE_TIMEOUT_SECONDS = 60
MAX_LIFETIME_SECONDS = 3600
LOG_LOCK = threading.Lock()


def normalize_idle_timeout(value, max_lifetime=MAX_LIFETIME_SECONDS):
    if isinstance(value, bool) or not isinstance(value, (int, float)):
        raise TypeError("idle timeout must be numeric")
    if math.isnan(value):
        raise ValueError("idle timeout must not be nan")
    if math.isinf(value):
        print("oikos-host-proxy: idle timeout inf clamped to max lifetime", file=sys.stderr, flush=True)
        return float(max_lifetime)
    if value <= 0:
        raise ValueError("idle timeout must be positive")
    return min(float(value), float(max_lifetime))


class BadRequestError(ValueError):
    pass


def check_port_value(port):
    if isinstance(port, bool) or not isinstance(port, int):
        raise TypeError("port must be int")
    if not (1 <= port <= 65535):
        raise ValueError("port out of range")
    return port


def check_mux_port(port):
    if isinstance(port, bool) or not isinstance(port, int):
        raise TypeError("port must be int")
    if not (1 <= port <= 4294967295):
        raise ValueError("port out of range")
    return port


def normalize_host(host):
    text = str(host).strip().lower()
    if text.startswith("[") and text.endswith("]"):
        text = text[1:-1]
    return text.rstrip(".")


def parse_port_text(text):
    if not text or not text.isascii() or not text.isdigit():
        raise BadRequestError("invalid port")
    return check_port_value(int(text))


def parse_allow_entry(entry):
    if not isinstance(entry, str):
        raise ValueError("egressAllow entry must be string")
    text = entry.strip().lower()
    if not text:
        raise ValueError("egressAllow entry empty")
    if text.startswith("["):
        end = text.find("]")
        if end < 0:
            raise ValueError("invalid egressAllow entry")
        host = normalize_host(text[1:end])
        rest = text[end + 1:]
        if rest == "":
            return host, None
        if rest.startswith(":"):
            return host, parse_port_text(rest[1:])
        raise ValueError("invalid egressAllow entry")
    if text.count(":") == 1:
        host_text, port_text = text.split(":", 1)
        return normalize_host(host_text), parse_port_text(port_text)
    return normalize_host(text), None


def validate_allowlist(values):
    if not isinstance(values, list):
        raise ValueError("egressAllow must be array")
    result = []
    for entry in values:
        parse_allow_entry(entry)
        result.append(entry.strip())
    return result


def host_matches(pattern, host):
    pattern_text = normalize_host(pattern)
    host_text = normalize_host(host)
    if not pattern_text or not host_text:
        return False
    if pattern_text == "*":
        return True
    if pattern_text.startswith("*."):
        suffix = pattern_text[1:]
        if len(host_text) <= len(suffix):
            return False
        return host_text.endswith(suffix)
    return pattern_text == host_text


def match_allowlist(host, port, allowlist):
    port = check_port_value(port)
    for entry in allowlist or []:
        try:
            pattern, pattern_port = parse_allow_entry(entry)
        except (ValueError, TypeError):
            continue
        if pattern_port is not None and pattern_port != port:
            continue
        if host_matches(pattern, host):
            return True
    return False


def is_ip_literal(host):
    try:
        ipaddress.ip_address(normalize_host(host))
        return True
    except ValueError:
        return False


def canonical_ip(value):
    return str(ipaddress.ip_address(str(value).strip()))


def is_global_ip(value):
    try:
        return ipaddress.ip_address(value).is_global
    except ValueError:
        return False


def exact_ip_allowlisted(ip, port, allowlist):
    try:
        target = canonical_ip(ip)
    except ValueError:
        return False
    for entry in allowlist or []:
        try:
            pattern, pattern_port = parse_allow_entry(entry)
        except (ValueError, TypeError):
            continue
        if pattern_port is not None and pattern_port != port:
            continue
        if "*" in pattern:
            continue
        try:
            if canonical_ip(pattern) == target:
                return True
        except ValueError:
            continue
    return False


def select_targets(host, port, allowlist, resolved):
    port = check_port_value(port)
    if not match_allowlist(host, port, allowlist):
        return False, "not-allowed", []
    if is_ip_literal(host):
        ip = canonical_ip(host)
        if not is_global_ip(ip) and not exact_ip_allowlisted(ip, port, allowlist):
            return False, "non-global-destination", []
        return True, "allowed", [ip]
    targets = []
    for value in resolved or []:
        try:
            targets.append(canonical_ip(value))
        except ValueError:
            return False, "non-global-destination", []
    if not targets:
        return False, "dns-empty", []
    for ip in targets:
        if not is_global_ip(ip) and not exact_ip_allowlisted(ip, port, allowlist):
            return False, "non-global-destination", []
    return True, "allowed", targets


def resolve_host(host, port):
    infos = socket.getaddrinfo(host, port, type=socket.SOCK_STREAM)
    result = []
    for info in infos:
        ip = info[4][0]
        if ip not in result:
            result.append(ip)
    return result


def connect_upstream(ip, port, timeout=10):
    return socket.create_connection((ip, port), timeout=timeout)


def parse_request_line(head):
    text = head.decode("iso-8859-1")
    lines = text.replace("\r\n", "\n").split("\n")
    if not lines or not lines[0].strip():
        raise BadRequestError("empty request")
    parts = lines[0].split()
    if len(parts) != 3:
        raise BadRequestError("bad request line")
    method, target, version = parts
    if not version.startswith("HTTP/1."):
        raise BadRequestError("bad http version")
    return method, target, version


def parse_connect_target(target):
    text = str(target).strip()
    if not text:
        raise BadRequestError("empty target")
    for ch in text:
        if ch.isspace() or ch in "/\\@?" or ch == chr(35):
            raise BadRequestError("invalid target")
    if text.startswith("["):
        end = text.find("]")
        if end < 0:
            raise BadRequestError("invalid ipv6 target")
        host = normalize_host(text[1:end])
        rest = text[end + 1:]
        if not rest.startswith(":"):
            raise BadRequestError("missing port")
        port = parse_port_text(rest[1:])
    else:
        if text.count(":") != 1:
            raise BadRequestError("target must be host:port")
        host_text, port_text = text.split(":", 1)
        host = normalize_host(host_text)
        port = parse_port_text(port_text)
    if not host or host.startswith(".") or host.startswith("-") or ".." in host:
        raise BadRequestError("invalid host")
    for ch in host:
        if not (ch.isascii() and (ch.isalnum() or ch in "-.:")):
            raise BadRequestError("invalid host")
    if not is_ip_literal(host):
        for label in host.split("."):
            if not label or len(label) > 63 or label.startswith("-") or label.endswith("-"):
                raise BadRequestError("invalid host label")
    return host, port


def read_http_head(sock, limit=MAX_HEAD_BYTES):
    data = b""
    while b"\r\n\r\n" not in data and b"\n\n" not in data:
        chunk = sock.recv(4096)
        if not chunk:
            raise BadRequestError("eof before http head complete")
        data += chunk
        if len(data) > limit:
            raise BadRequestError("http head too large")
    if b"\r\n\r\n" in data:
        head, leftover = data.split(b"\r\n\r\n", 1)
        return head, leftover
    head, leftover = data.split(b"\n\n", 1)
    return head, leftover


def proxy_response_bytes(status):
    reasons = {200: "Connection Established", 400: "Bad Request", 403: "Forbidden", 405: "Method Not Allowed", 502: "Bad Gateway"}
    reason = reasons.get(status, "Unknown")
    return ("HTTP/1.1 " + str(status) + " " + reason + "\r\nContent-Length: 0\r\n\r\n").encode("ascii")


def make_log_event(decision, reason, host, port, resolved, status):
    return {
        "ts": datetime.now(timezone.utc).isoformat(),
        "decision": decision,
        "reason": reason,
        "host": host,
        "port": port,
        "resolved": list(resolved or []),
        "status": status,
    }


def append_egress_log(path, event):
    if not path:
        return
    line = json.dumps(event, sort_keys=True) + "\n"
    with LOG_LOCK:
        parent = os.path.dirname(os.path.abspath(path))
        os.makedirs(parent, exist_ok=True)
        with open(path, "a", encoding="utf-8") as handle:
            handle.write(line)


def send_status(client, status):
    try:
        client.sendall(proxy_response_bytes(status))
        return True
    except OSError:
        return False


def handle_proxy_connection(client, allowlist, resolver=None, connector=None, logger=None, timeout=10, idle_timeout=IDLE_TIMEOUT_SECONDS):
    if resolver is None:
        resolver = resolve_host
    if connector is None:
        connector = connect_upstream
    try:
        client.settimeout(timeout)
    except OSError:
        pass

    def emit(event):
        if logger is not None:
            logger(event)

    try:
        head, leftover = read_http_head(client)
    except (BadRequestError, OSError):
        send_status(client, 400)
        emit(make_log_event("deny", "bad-request", "", 0, [], 400))
        return None
    try:
        method, target, _version = parse_request_line(head)
    except BadRequestError:
        send_status(client, 400)
        emit(make_log_event("deny", "bad-request", "", 0, [], 400))
        return None
    if method != "CONNECT":
        send_status(client, 405)
        emit(make_log_event("deny", "unsupported-method", target, 0, [], 405))
        return None
    try:
        host, port = parse_connect_target(target)
    except BadRequestError:
        send_status(client, 400)
        emit(make_log_event("deny", "bad-request", target, 0, [], 400))
        return None
    if not match_allowlist(host, port, allowlist):
        send_status(client, 403)
        emit(make_log_event("deny", "not-allowed", host, port, [], 403))
        return None
    if is_ip_literal(host):
        resolved = [canonical_ip(host)]
    else:
        try:
            resolved = resolver(host, port)
        except OSError:
            send_status(client, 502)
            emit(make_log_event("deny", "dns-failed", host, port, [], 502))
            return None
    allowed, reason, targets = select_targets(host, port, allowlist, resolved)
    if not allowed:
        status = 502 if reason == "dns-empty" else 403
        send_status(client, status)
        emit(make_log_event("deny", reason, host, port, resolved, status))
        return None
    upstream = None
    for ip in targets:
        try:
            upstream = connector(ip, port, timeout)
        except OSError:
            upstream = None
            continue
        break
    if upstream is None:
        send_status(client, 502)
        emit(make_log_event("deny", "upstream-connect-failed", host, port, targets, 502))
        return None
    if not send_status(client, 200):
        try:
            upstream.close()
        except OSError:
            pass
        return None
    emit(make_log_event("allow", "allowed", host, port, targets, 200))
    if leftover:
        try:
            upstream.sendall(leftover)
        except OSError:
            try:
                upstream.close()
            except OSError:
                pass
            return None
    try:
        client.settimeout(idle_timeout)
        upstream.settimeout(idle_timeout)
    except OSError:
        pass
    return upstream


def forward_bidirectional(left, right, idle_timeout=IDLE_TIMEOUT_SECONDS, max_lifetime=MAX_LIFETIME_SECONDS, clock=time.monotonic):
    idle_timeout = normalize_idle_timeout(idle_timeout, max_lifetime)
    deadline = clock() + float(max_lifetime)

    def pump(source, destination):
        try:
            while True:
                remaining = deadline - clock()
                if remaining <= 0:
                    break
                try:
                    source.settimeout(min(idle_timeout, remaining))
                except OSError:
                    pass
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

    first = threading.Thread(target=pump, args=(left, right), daemon=True)
    second = threading.Thread(target=pump, args=(right, left), daemon=True)
    first.start()
    second.start()
    first.join()
    second.join()


def serve_connection(client, allowlist, resolver=None, connector=None, logger=None, timeout=10, idle_timeout=IDLE_TIMEOUT_SECONDS, max_lifetime=MAX_LIFETIME_SECONDS):
    idle_timeout = normalize_idle_timeout(idle_timeout, max_lifetime)
    upstream = None
    try:
        upstream = handle_proxy_connection(client, allowlist, resolver, connector, logger, timeout, idle_timeout)
        if upstream is not None:
            forward_bidirectional(client, upstream, idle_timeout, max_lifetime)
    except OSError:
        pass
    finally:
        for sock in (client, upstream):
            if sock is not None:
                try:
                    sock.close()
                except OSError:
                    pass


def guest_uds_path(uds_base, port):
    checked = check_mux_port(port)
    return str(uds_base) + "_" + str(checked)


def make_unix_listener(path):
    if os.path.exists(path):
        mode = os.stat(path).st_mode
        if not stat.S_ISSOCK(mode):
            raise ValueError("listen path exists and is not a socket: " + str(path))
        os.unlink(path)
    listener = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    try:
        old_umask = os.umask(0o077)
        try:
            listener.bind(path)
            listener.listen(64)
        finally:
            os.umask(old_umask)
        os.chmod(path, 0o600)
        listener.settimeout(0.5)
        return listener
    except BaseException:
        listener.close()
        raise


def rebind_unix_listener_if_missing(listener, path):
    if os.path.exists(path):
        return listener
    try:
        listener.close()
    except OSError:
        pass
    return make_unix_listener(path)


def make_vsock_listener(port):
    checked = check_mux_port(port)
    if checked > 65535:
        raise ValueError("vsock listen port out of range")
    family = getattr(socket, "AF_VSOCK")
    cid_any = getattr(socket, "VMADDR_CID_ANY", -1)
    listener = socket.socket(family, socket.SOCK_STREAM)
    try:
        listener.bind((cid_any, checked))
        listener.listen(64)
        listener.settimeout(0.5)
        return listener
    except BaseException:
        listener.close()
        raise


def _run_serve_connection(client, allowlist, resolver, connector, logger, timeout, idle_timeout, semaphore, max_lifetime=MAX_LIFETIME_SECONDS):
    try:
        serve_connection(client, allowlist, resolver, connector, logger, timeout, idle_timeout, max_lifetime)
    finally:
        semaphore.release()


def serve(listener, allowlist, resolver=None, connector=None, logger=None, timeout=10, stop_event=None, listen_path=None, max_connections=MAX_CONNECTIONS, idle_timeout=IDLE_TIMEOUT_SECONDS, max_lifetime=MAX_LIFETIME_SECONDS):
    idle_timeout = normalize_idle_timeout(idle_timeout, max_lifetime)
    semaphore = threading.Semaphore(max_connections)
    try:
        while stop_event is None or not stop_event.is_set():
            try:
                client, _addr = listener.accept()
            except socket.timeout:
                if listen_path is not None:
                    listener = rebind_unix_listener_if_missing(listener, listen_path)
                continue
            except OSError:
                if stop_event is not None and stop_event.is_set():
                    break
                raise
            if not semaphore.acquire(blocking=False):
                print("oikos-host-proxy: connection limit reached; rejecting connection", file=sys.stderr, flush=True)
                if logger is not None:
                    logger(make_log_event("deny", "connection-limit", "", 0, [], 503))
                try:
                    client.close()
                except OSError:
                    pass
                continue
            thread = threading.Thread(
                target=_run_serve_connection,
                args=(client, allowlist, resolver, connector, logger, timeout, idle_timeout, semaphore, max_lifetime),
                daemon=True,
            )
            try:
                thread.start()
            except RuntimeError:
                semaphore.release()
                try:
                    client.close()
                except OSError:
                    pass
                print("oikos-host-proxy: failed to start connection thread; released semaphore", file=sys.stderr, flush=True)
                continue
    finally:
        try:
            listener.close()
        except OSError:
            pass


def format_mux_connect(port):
    return b"CONNECT " + str(check_mux_port(port)).encode("ascii") + b"\n"


def format_mux_ok(port):
    return b"OK " + str(check_mux_port(port)).encode("ascii") + b"\n"


def parse_mux_line(data, verb):
    if isinstance(data, bool) or not isinstance(data, (bytes, bytearray)):
        raise TypeError("mux line must be bytes")
    raw = bytes(data)
    if not raw.endswith(b"\n"):
        raise BadRequestError("mux line must end with newline")
    text = raw[:-1]
    if text.endswith(b"\r"):
        text = text[:-1]
    try:
        decoded = text.decode("ascii")
    except UnicodeDecodeError as exc:
        raise BadRequestError("mux line not ascii") from exc
    parts = decoded.split(" ")
    if len(parts) != 2 or parts[0] != verb:
        raise BadRequestError("bad mux line")
    if not parts[1].isascii() or not parts[1].isdigit():
        raise BadRequestError("bad mux port")
    return check_mux_port(int(parts[1]))


def parse_mux_connect(data):
    return parse_mux_line(data, "CONNECT")


def parse_mux_ok(data):
    return parse_mux_line(data, "OK")


def read_mux_line(sock, limit=256):
    data = b""
    while b"\n" not in data:
        chunk = sock.recv(64)
        if not chunk:
            raise BadRequestError("eof before mux line complete")
        data += chunk
        if len(data) > limit:
            raise BadRequestError("mux line too large")
    line, _rest = data.split(b"\n", 1)
    return line + b"\n"


def dial_guest_via_mux(uds_base, guest_port, timeout=10):
    sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    try:
        sock.settimeout(timeout)
        sock.connect(str(uds_base))
        sock.sendall(format_mux_connect(guest_port))
        assigned = parse_mux_ok(read_mux_line(sock))
        return sock, assigned
    except BaseException:
        sock.close()
        raise


def load_allowlist(runtime_spec=None, egress_allow_json=None, entries=None):
    allow = []
    if runtime_spec:
        with open(runtime_spec, "r", encoding="utf-8") as handle:
            spec = json.load(handle)
        if not isinstance(spec, dict):
            raise ValueError("runtime spec must be object")
        allow.extend(validate_allowlist(spec.get("egressAllow", [])))
    if egress_allow_json is not None:
        allow.extend(validate_allowlist(json.loads(egress_allow_json)))
    for entry in entries or []:
        allow.extend(validate_allowlist([entry]))
    return allow


def main(argv=None):
    parser = argparse.ArgumentParser(prog="oikos-host-proxy")
    parser.add_argument("--uds-base", default=None)
    parser.add_argument("--port", type=int, default=DEFAULT_PORT)
    parser.add_argument("--vsock-listen", action="store_true")
    parser.add_argument("--egress-allow-json", default=None)
    parser.add_argument("--allow", action="append", default=[])
    parser.add_argument("--runtime-spec", default=None)
    parser.add_argument("--log-file", default=None)
    parser.add_argument("--timeout", type=float, default=10)
    parser.add_argument("--max-connections", type=int, default=MAX_CONNECTIONS)
    parser.add_argument("--idle-timeout", type=float, default=IDLE_TIMEOUT_SECONDS)
    args = parser.parse_args(argv)
    if not args.uds_base and not args.vsock_listen:
        parser.error("one of --uds-base or --vsock-listen is required")
    try:
        allowlist = load_allowlist(args.runtime_spec, args.egress_allow_json, args.allow)
        check_port_value(args.port)
        if isinstance(args.max_connections, bool) or not isinstance(args.max_connections, int) or args.max_connections < 1:
            raise ValueError("max-connections must be a positive int")
        args.idle_timeout = normalize_idle_timeout(args.idle_timeout)
    except (ValueError, TypeError, OSError) as exc:
        print("oikos-host-proxy: invalid configuration: " + str(exc), file=sys.stderr, flush=True)
        return 2

    def logger(event):
        append_egress_log(args.log_file, event)
        print(json.dumps(event, sort_keys=True), file=sys.stderr, flush=True)

    listener = None
    listen_path = None
    try:
        if args.uds_base:
            listen_path = guest_uds_path(args.uds_base, args.port)
            listener = make_unix_listener(listen_path)
            print("oikos-host-proxy: listening on " + listen_path, file=sys.stderr, flush=True)
        else:
            listener = make_vsock_listener(args.port)
            print("oikos-host-proxy: listening on vsock port " + str(args.port), file=sys.stderr, flush=True)
        serve(listener, allowlist, None, None, logger, args.timeout, None, listen_path, args.max_connections, args.idle_timeout)
    except KeyboardInterrupt:
        return 130
    except (OSError, ValueError) as exc:
        print("oikos-host-proxy: " + str(exc), file=sys.stderr, flush=True)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
