#!/usr/bin/env python3
"""Local test station for drop-out tests: http://radio:8000/live.mp3 (MP3 128k CBR, ICY).
http://radio:8000/plain.mp3 is the same without any ICY header or metadata.
http://radio:8000/preroll.m3u is a TuneIn-like playlist: a 5 s on-demand ad (Content-Length; its URL changes with every fetch, as TuneIn's), then live.mp3 (#35).

Plays /noise.mp3 in a loop at real-time speed. The position follows the wall clock,
so a restarted server goes on "live". While /tmp/down exists the server is gone:
open connections end and new ones are refused (see Dockerfile).
"""
import http.server, os, threading, time

DATA = open("/noise.mp3", "rb").read()
BPS = 16000        # 128 kbit/s
BURST = int(os.environ.get("BURST") or 2) * BPS    # sent at once, like real stations (s)
METAINT = 16000


def watch_down():
    while not os.path.exists("/tmp/down"):
        time.sleep(0.1)
    os._exit(0)    # the kernel closes every connection: the station is gone


class Station(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.0"

    def do_GET(self):
        if self.path.startswith("/preroll"):
            return self.send_file("audio/x-mpegurl", f"http://radio:8000/ad.mp3?skey={time.time()}\nhttp://radio:8000/live.mp3\n".encode())
        if self.path.startswith("/ad"):
            return self.send_file("audio/mpeg", DATA[:5 * BPS])
        plain = self.path.startswith("/plain")
        icy = self.headers.get("Icy-MetaData") == "1" and not plain
        self.send_response(200)
        self.send_header("Content-Type", "audio/mpeg")
        if not plain:
            self.send_header("icy-br", "128")
            self.send_header("icy-name", "Spike test radio")
        if icy:
            self.send_header("icy-metaint", str(METAINT))
        self.end_headers()

        pos = int(time.time() * BPS) % len(DATA)
        t0, sent, toMeta = time.time(), 0, METAINT
        while True:
            due = BURST + int((time.time() - t0) * BPS) - sent
            while due > 0:
                n = min(due, len(DATA) - pos, toMeta if icy else due)
                self.wfile.write(DATA[pos:pos + n])
                pos, sent, due, toMeta = (pos + n) % len(DATA), sent + n, due - n, toMeta - n
                if icy and toMeta == 0:
                    meta = f"StreamTitle='Spike - minute {int(time.time() // 60) % 60}';".encode()
                    meta += b"\0" * (-len(meta) % 16)
                    self.wfile.write(bytes([len(meta) // 16]) + meta)
                    toMeta = METAINT
            time.sleep(0.05)

    def send_file(self, ctype, body):
        self.send_response(200)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, fmt, *args):
        print(self.address_string(), fmt % args, flush=True)


threading.Thread(target=watch_down, daemon=True).start()
http.server.ThreadingHTTPServer(("", 8000), Station).serve_forever()
