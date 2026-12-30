"""Local demo server. The optional encoder stays on this computer."""
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
import argparse
import json
from pathlib import Path
from threading import Lock

class Handler(SimpleHTTPRequestHandler):
    def __init__(self, *args, **kwargs):
        super().__init__(*args, directory=str(Path('web').resolve()), **kwargs)

    def do_POST(self):
        if self.path != '/embed' or encoder is None:
            return self.send_error(404)
        if self.headers.get('Origin') != origin or self.headers.get_content_type() != 'application/json':
            return self.send_error(403)
        try:
            size = int(self.headers.get('Content-Length', '0'))
            if not 0 < size <= 16384:
                return self.send_error(413)
            text = json.loads(self.rfile.read(size))['text']
            if not isinstance(text, str) or not text.strip():
                return self.send_error(400)
        except (KeyError, ValueError, TypeError):
            return self.send_error(400)
        with lock:
            response = json.dumps({'vector':encoder.encode([text])[0], 'model':IDENTITY}).encode()
        self.send_response(200)
        self.send_header('Content-Type','application/json')
        self.send_header('Content-Length',str(len(response)))
        self.end_headers()
        self.wfile.write(response)

if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('--embed', action='store_true')
    parser.add_argument('--port', type=int, default=8173)
    args = parser.parse_args()
    encoder, lock = None, Lock()
    if args.embed:
        from embeddings import Encoder, IDENTITY
        encoder = Encoder()
    with ThreadingHTTPServer(('127.0.0.1', args.port), Handler) as server:
        origin = 'http://127.0.0.1:' + str(server.server_port)
        print(origin, flush=True)
        server.serve_forever()
