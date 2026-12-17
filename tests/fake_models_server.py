#!/usr/bin/env python3
"""Fake OpenAI-compatible backend for the update.sh tests.

Serves only what update.sh asks a provider for:

    GET <path>  ->  200 {"object": "list", "data": [{"id": "<model>"}, ...]}

where <path> is /v1/models unless --path is given. Any other path is a 404.
With --token, a request whose Authorization header is not "Bearer <token>"
gets a 401, the way a real backend answers a bad key. With --tls-cert and
--tls-key the server speaks HTTPS instead of HTTP.

Usage:
    fake_models_server.py --portfile FILE [--token TOKEN] [--path PATH]...
                          [--tls-cert FILE --tls-key FILE] [--] [MODEL_ID ...]

The server listens on 127.0.0.1 on a free port and writes that port number to
FILE once it is accepting connections.
"""

import argparse
import json
import os
import socketserver
import ssl
import sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from typing import List, Optional, Tuple


class ModelsServer(ThreadingHTTPServer):
    """HTTP server that skips the reverse-DNS lookup HTTPServer does on bind.

    HTTPServer.server_bind resolves the bound host with socket.getfqdn(),
    which can stall for seconds when the network's DNS is slow to answer. A
    local test server has no use for that name.
    """

    def server_bind(self) -> None:
        """Bind the socket and record the address without a reverse lookup."""
        socketserver.TCPServer.server_bind(self)
        host, port = self.server_address[:2]
        self.server_name = host
        self.server_port = port


def build_handler(model_ids: List[str], token: Optional[str], paths: List[str]) -> type:
    """Create a request handler that lists model_ids at each path in paths."""

    class ModelsHandler(BaseHTTPRequestHandler):
        """Answers GET on the configured paths; every other request is an error."""

        def do_GET(self) -> None:
            status, payload = self.route()
            body = json.dumps(payload).encode("utf-8")
            self.send_response(status)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def route(self) -> Tuple[int, dict]:
            """Return the (status, payload) for the current request."""
            if self.path not in paths:
                return 404, {"error": "not found"}
            if token is not None and self.headers.get("Authorization") != "Bearer " + token:
                return 401, {"error": "unauthorized"}
            return 200, {"object": "list", "data": [{"id": model_id} for model_id in model_ids]}

    return ModelsHandler


def tls_context(certificate: str, key: str) -> ssl.SSLContext:
    """Build a server-side TLS context from a certificate and its key."""
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.load_cert_chain(certificate, key)
    return context


def write_port_file(path: str, port: int) -> None:
    """Record port in path, replacing the file atomically.

    A reader therefore never sees a half-written value.
    """
    temporary_path = path + ".tmp"
    with open(temporary_path, "w", encoding="utf-8") as handle:
        handle.write(str(port))
    os.replace(temporary_path, path)


def parse_args(argv: List[str]) -> argparse.Namespace:
    """Parse the command line."""
    parser = argparse.ArgumentParser(description="Fake OpenAI-compatible model-list server for tests.")
    parser.add_argument("--portfile", required=True, help="file that receives the port number once listening")
    parser.add_argument("--token", default=None, help="bearer token clients must present (unchecked when omitted)")
    parser.add_argument("--path", action="append", dest="paths", default=None, help="path that lists models (repeatable)")
    parser.add_argument("--tls-cert", default=None, help="certificate to serve HTTPS with")
    parser.add_argument("--tls-key", default=None, help="private key for --tls-cert")
    parser.add_argument("model_ids", nargs="*", help="model ids to list")
    return parser.parse_args(argv)


def main() -> None:
    """Listen on a free localhost port and serve requests until killed."""
    args = parse_args(sys.argv[1:])
    server = ModelsServer(("127.0.0.1", 0), build_handler(args.model_ids, args.token, args.paths or ["/v1/models"]))
    if args.tls_cert is not None:
        server.socket = tls_context(args.tls_cert, args.tls_key).wrap_socket(server.socket, server_side=True)
    write_port_file(args.portfile, server.server_address[1])
    server.serve_forever()


if __name__ == "__main__":
    main()
