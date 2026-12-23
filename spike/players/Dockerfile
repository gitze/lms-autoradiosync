FROM debian:trixie-slim
RUN apt-get update && apt-get install -y --no-install-recommends \
      squeezelite pulseaudio pulseaudio-utils libasound2-plugins python3-numpy \
    && rm -rf /var/lib/apt/lists/* \
    && useradd -m player
COPY asound.conf /etc/asound.conf
COPY start.sh measure.py gaps.py handover.py heard.py /usr/local/bin/
USER player
ENTRYPOINT ["/usr/local/bin/start.sh"]
