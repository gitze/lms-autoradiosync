# A software UPnP/DLNA renderer (gmrender-resurrect) for the UPnPBridge plugin (#24): plays into a null sink.
FROM debian:trixie-slim
RUN apt-get update && apt-get install -y --no-install-recommends gmediarender gstreamer1.0-plugins-base \
      gstreamer1.0-plugins-good gstreamer1.0-plugins-ugly gstreamer1.0-libav \
    && rm -rf /var/lib/apt/lists/*
CMD ["gmediarender", "-f", "spike-upnp", "-u", "6f1c3c4e-0b1a-4d2e-9a6b-24a0c0ffee24", "--gstout-audiosink=fakesink sync=true", "--logfile=/dev/stdout"]
