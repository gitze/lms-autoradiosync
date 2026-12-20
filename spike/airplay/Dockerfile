# The spike's players image plus an AirPlay path: squeeze2raop (the AirPlay bridge)
# sending to shairport-sync, a software AirPlay 1 receiver standing in for a speaker.
FROM debian:trixie-slim
ARG TARGETARCH
RUN apt-get update && apt-get install -y --no-install-recommends \
      squeezelite pulseaudio pulseaudio-utils libasound2-plugins python3-numpy \
      shairport-sync avahi-daemon dbus ca-certificates \
    && rm -rf /var/lib/apt/lists/* \
    && useradd -m player
# pinned upstream build of the bridge (philippe44/LMS-Raop)
RUN arch=$(case "$TARGETARCH" in amd64) echo x86_64;; arm64) echo aarch64;; *) echo "$TARGETARCH";; esac) \
    && apt-get update && apt-get install -y --no-install-recommends curl && rm -rf /var/lib/apt/lists/* \
    && curl -fsSL -o /usr/local/bin/squeeze2raop \
       https://raw.githubusercontent.com/philippe44/LMS-Raop/437ff68407da6f30699fac543025fa88b959df11/plugin/Bin/squeeze2raop-linux-$arch-static \
    && chmod 755 /usr/local/bin/squeeze2raop
COPY players/asound.conf /etc/asound.conf
COPY players/measure.py players/gaps.py players/track.py airplay/start.sh airplay/mix-start.sh airplay/air2-start.sh /usr/local/bin/
COPY airplay/shairport-sync.conf airplay/air1.conf airplay/air2.conf /etc/
ENTRYPOINT ["/usr/local/bin/start.sh"]
