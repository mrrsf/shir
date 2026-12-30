import http.server, os, sys
class H(http.server.SimpleHTTPRequestHandler):
    def do_GET(self):
        p = self.translate_path(self.path); d = open(p, 'rb').read(); r = self.headers.get('Range')
        a, z = 0, len(d) - 1
        if r: x, y = r.split('=')[1].split('-'); a = int(x); z = int(y) if y else len(d) - 1
        self.send_response(206 if r else 200); self.send_header('Content-Type', 'audio/mp4'); self.send_header('Accept-Ranges', 'bytes')
        self.send_header('Content-Length', str(z - a + 1)); self.send_header('Content-Range', f'bytes {a}-{z}/{len(d)}'); self.end_headers(); self.wfile.write(d[a:z + 1])
        sys.stderr.write(f'served {a}-{z}\n')
http.server.ThreadingHTTPServer(('127.0.0.1', 8765), H).serve_forever()
