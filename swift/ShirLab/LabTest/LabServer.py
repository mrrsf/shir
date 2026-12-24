import http.server,re,os
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(s):
        b=open(os.path.basename(s.path.split('?')[0]),'rb').read(); m=re.match(r'bytes=(\d+)-(\d+)',s.headers.get('Range',''))
        a,z=(int(m[1]),min(int(m[2]),len(b)-1)) if m else (0,len(b)-1)
        s.send_response(206 if m else 200); s.send_header('Content-Range',f'bytes {a}-{z}/{len(b)}'); s.send_header('Content-Length',str(z-a+1)); s.end_headers(); s.wfile.write(b[a:z+1])
http.server.ThreadingHTTPServer(('127.0.0.1',8099),H).serve_forever()
