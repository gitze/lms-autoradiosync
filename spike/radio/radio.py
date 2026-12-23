#!/usr/bin/env python3
"""Local test station for drop-out tests: http://radio:8000/live.mp3 (MP3 128k CBR, ICY).
http://radio:8000/plain.mp3 is the same without any ICY header or metadata.
http://radio:8000/two.mp3 is a second station: as live.mp3, 150 s further on in the noise, its own name and titles.
http://radio:8000/preroll.m3u is a TuneIn-like playlist: a 5 s on-demand ad (Content-Length; its URL changes with every fetch, as TuneIn's), then live.mp3 (#35).
http://radio:8000/preroll-redirect.m3u is the same, but the ad's first fetch (Lyrion's scan) gets a redirect 2 s late,
later ones (the player) the ad in real time (#47).
http://radio:8000/live-ad.mp3 is live.mp3, but every connection hears a 15 s ad (a tone) first, inside the stream and marked
in the ICY metadata as AdsWizz does.

Plays /noise.mp3 in a loop at real-time speed. The position follows the wall clock,
so a restarted server goes on "live". While /tmp/down exists the server is gone:
open connections end and new ones are refused (see Dockerfile).
"""
import http.server, os, threading, time

DATA = open("/noise.mp3", "rb").read()
AD = open("/ad.mp3", "rb").read()
BPS = 16000        # 128 kbit/s
BURST = int(os.environ.get("BURST") or 2) * BPS    # sent at once, like real stations (s)
METAINT = 16000
SEEN = set()      # /adr URLs fetched before


def watch_down():
    while not os.path.exists("/tmp/down"):
        time.sleep(0.1)
    os._exit(0)    # the kernel closes every connection: the station is gone


class Station(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.0"

    def do_GET(self):
        if self.path.startswith("/preroll"):
            # /preroll-redirect.m3u: the first fetch of the ad (Lyrion's scan) gets a redirect 2 s late, so the station's scan
            # ends first and Lyrion then swaps the ad's entry; later fetches (the player) get the ad itself,
            # in real time, so the player is still loading it when the swap comes (#47)
            ad = "adr" if self.path.startswith("/preroll-redirect") else "ad"
            return self.send_file("audio/x-mpegurl", f"http://radio:8000/{ad}.mp3?skey={time.time()}\nhttp://radio:8000/live.mp3\n".encode())
        if self.path.startswith("/adr") and self.path not in SEEN:
            SEEN.add(self.path)
            time.sleep(2)
            self.send_response(302)
            self.send_header("Location", self.path.replace("/adr.mp3", "/ad.mp3", 1))
            self.send_header("Content-Length", "0")
            return self.end_headers()
        if self.path.startswith("/ad"):
            return self.send_file("audio/mpeg", DATA[:5 * BPS], paced=self.path.startswith("/adr"))
        plain, two = self.path.startswith("/plain"), self.path.startswith("/two")
        icy = self.headers.get("Icy-MetaData") == "1" and not plain
        self.send_response(200)
        self.send_header("Content-Type", "audio/mpeg")
        if not plain:
            self.send_header("icy-br", "128")
            self.send_header("icy-name", "Spike test radio 2" if two else "Spike test radio")
        if icy:
            self.send_header("icy-metaint", str(METAINT))
        self.end_headers()

        pos = (int(time.time() * BPS) + (150 * BPS if two else 0)) % len(DATA)
        t0, sent, toMeta = time.time(), 0, METAINT
        ad = AD if self.path.startswith("/live-ad") else b""
        marked = False
        while True:
            due = BURST + int((time.time() - t0) * BPS) - sent
            while due > 0 and ad:
                n = min(due, len(ad), toMeta if icy else due)
                self.wfile.write(ad[:n])
                ad, sent, due, toMeta = ad[n:], sent + n, due - n, toMeta - n
                if icy and toMeta == 0:
                    # marked once, as the real one; the blocks after it are empty until the ad is over
                    meta = b"" if marked else b"StreamTitle='';StreamUrl='';adw_ad='true';durationMilliseconds='15000';adId='1';insertionType='preroll';"
                    meta += b"\0" * (-len(meta) % 16)
                    self.wfile.write(bytes([len(meta) // 16]) + meta)
                    toMeta, marked = METAINT, True
                if not ad:
                    # real stations cut on a frame: else the players lose frames there and are out of step by them
                    pos = DATA.find(DATA[:2], int(time.time() * BPS) % (len(DATA) - 4 * METAINT))
            while due > 0:
                n = min(due, len(DATA) - pos, toMeta if icy else due)
                self.wfile.write(DATA[pos:pos + n])
                pos, sent, due, toMeta = (pos + n) % len(DATA), sent + n, due - n, toMeta - n
                if icy and toMeta == 0:
                    meta = f"StreamTitle='{"Two" if two else "Spike"} - minute {int(time.time() // 60) % 60}';".encode()
                    meta += b"\0" * (-len(meta) % 16)
                    self.wfile.write(bytes([len(meta) // 16]) + meta)
                    toMeta = METAINT
            time.sleep(0.05)

    def send_file(self, ctype, body, paced=False):
        self.send_response(200)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        step = BPS // 10 if paced else len(body)    # paced: in real time, as a slow server
        for i in range(0, len(body), step):
            self.wfile.write(body[i:i + step])
            if paced:
                time.sleep(0.1)

    def log_message(self, fmt, *args):
        print(self.address_string(), fmt % args, flush=True)


threading.Thread(target=watch_down, daemon=True).start()
http.server.ThreadingHTTPServer(("", 8000), Station).serve_forever()
