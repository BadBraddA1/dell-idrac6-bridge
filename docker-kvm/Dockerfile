FROM --platform=linux/amd64 ubuntu:20.04

ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update && apt-get install -y --no-install-recommends \
    openjdk-8-jre-headless \
    wget \
    ca-certificates \
    libssl1.1 \
    xvfb \
    x11vnc \
    fluxbox \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /app
COPY start-kvm.sh /start-kvm.sh
COPY idrac6-java.security /app/java.security
RUN chmod +x /start-kvm.sh

ENV DISPLAY=:99
EXPOSE 5900

CMD ["/start-kvm.sh"]
