FROM debian:trixie-slim
RUN apt-get update && apt-get install -y --no-install-recommends python3 python3-numpy lame \
    && rm -rf /var/lib/apt/lists/*
# 5 min of noise: no repeats within measure.py's 30 s lag range; -t: no Xing frame at the loop point
RUN python3 -c "import numpy as n, sys; sys.stdout.buffer.write((n.random.default_rng(1).standard_normal((44100*300, 2))*3000).astype('<i2').tobytes())" \
    | lame -r -s 44.1 --bitwidth 16 --signed --little-endian -m j -b 128 --cbr -t - /noise.mp3
COPY radio.py /
# touch /tmp/down: station gone (connections end, new ones refused); rm /tmp/down: back
CMD ["sh", "-c", "while :; do [ -e /tmp/down ] && sleep 0.2 || python3 -u /radio.py; done"]
