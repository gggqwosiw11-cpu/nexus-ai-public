#!/usr/bin/env python3
"""Start disposable loopback TLS fixtures and print XCTest pin configuration."""
import hashlib
import http.server
import json
import pathlib
import signal
import socket
import ssl
import subprocess
import tempfile
import threading
import time

TOKEN = "fixture-token-never-use-in-production-0123456789"
ROOT = pathlib.Path(__file__).resolve().parents[1]
READY = pathlib.Path("/tmp/nexus-vps-ready")


class Handler(http.server.BaseHTTPRequestHandler):
    jobs = {}

    def log_message(self, *_):
        pass

    def respond(self, obj, status=200):
        data = json.dumps(obj).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        if self.headers.get("Authorization") != "Bearer " + TOKEN:
            return self.respond({"error": "unauthorized"}, 401)
        if self.path == "/v1/health":
            return self.respond({"service": "nexus-chat-v1"})
        if self.path.startswith("/v1/jobs/"):
            return self.respond(self.jobs.get(self.path, {"error": "missing"}), 404 if self.path not in self.jobs else 200)
        self.respond({"error": "missing"}, 404)

    def do_PUT(self):
        if self.headers.get("Authorization") != "Bearer " + TOKEN:
            return self.respond({"error": "unauthorized"}, 401)
        if not self.path.startswith("/v1/jobs/"):
            return self.respond({"error": "missing"}, 404)
        try:
            request = json.loads(self.rfile.read(int(self.headers.get("Content-Length", "0"))))
        except Exception:
            return self.respond({"error": "invalid"}, 400)
        self.jobs[self.path] = {"status": "done", "text": "fixture response" if request.get("text") == "fixture" else "unexpected"}
        self.respond({"status": "running"})


def cert(directory, name, ip_san):
    key, pem, conf = (directory / f"{name}.{ext}" for ext in ("key", "pem", "cnf"))
    conf.write_text("""[req]
distinguished_name=dn
prompt=no
x509_extensions=ext
[dn]
CN=Nexus Chat
[ext]
basicConstraints=critical,CA:FALSE
keyUsage=critical,digitalSignature,keyEncipherment
extendedKeyUsage=serverAuth
subjectAltName=IP:127.0.0.%s
""" % ("1" if ip_san else "2"), encoding="ascii")
    subprocess.run(["openssl", "req", "-x509", "-newkey", "rsa:2048", "-sha256", "-nodes", "-days", "365",
                    "-keyout", str(key), "-out", str(pem), "-config", str(conf)],
                   check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    der = subprocess.check_output(["openssl", "x509", "-in", str(pem), "-outform", "DER"])
    return key, pem, hashlib.sha256(der).hexdigest()


def serve(port, key, pem):
    server = http.server.ThreadingHTTPServer(("127.0.0.1", port), Handler)
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.load_cert_chain(str(pem), str(key))
    server.socket = context.wrap_socket(server.socket, server_side=True)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    return server


def wait_ready(port):
    deadline = time.monotonic() + 10
    while time.monotonic() < deadline:
        try:
            with socket.create_connection(("127.0.0.1", port), timeout=.2):
                return
        except OSError:
            time.sleep(.1)
    raise RuntimeError(f"fixture failed to listen on {port}")


def main():
    temp = tempfile.TemporaryDirectory(prefix="nexus-vps-loopback-")
    directory = pathlib.Path(temp.name)
    key1, pem1, pin1 = cert(directory, "correct", True)
    key2, pem2, pin2 = cert(directory, "wrong-san", False)
    servers = [serve(18443, key1, pem1), serve(18444, key2, pem2)]
    for port in (18443, 18444):
        wait_ready(port)
    test_source = ROOT / "NexusAITests" / "VPSLoopbackTests.swift"
    source = test_source.read_text(encoding="utf-8")
    original = source
    assert "__VPS_LOOPBACK_FINGERPRINT__" in original and "__VPS_WRONG_SAN_FINGERPRINT__" in original
    source = source.replace("__VPS_LOOPBACK_FINGERPRINT__", pin1).replace("__VPS_WRONG_SAN_FINGERPRINT__", pin2)
    test_source.write_text(source, encoding="utf-8")
    READY.write_text(f"VPS_LOOPBACK_FINGERPRINT={pin1}\nVPS_WRONG_SAN_FINGERPRINT={pin2}\n", encoding="ascii")
    print(f"TLS fixture ready; generated XCTest pins in {test_source} and readiness file {READY}.", flush=True)
    print("Fixture ready on 127.0.0.1:18443 and :18444; keep this process alive during xcodebuild test.", flush=True)
    signal.signal(signal.SIGTERM, signal.default_int_handler)
    try:
        while True:
            time.sleep(3600)
    except KeyboardInterrupt:
        pass
    finally:
        READY.unlink(missing_ok=True)
        test_source.write_text(original, encoding="utf-8")
        for server in servers:
            server.shutdown()
        temp.cleanup()


if __name__ == "__main__":
    main()
