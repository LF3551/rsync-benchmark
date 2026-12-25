# One image for both ends: rsync 3.x, OpenSSH, the current rclone release, zstd, lz4 and tc for link shaping.
FROM debian:trixie-slim
RUN apt-get update && apt-get install -y --no-install-recommends \
      rsync openssh-server openssh-client zstd lz4 iproute2 ca-certificates curl xz-utils procps \
    && curl -fsSL -o /tmp/rclone.deb "https://downloads.rclone.org/rclone-current-linux-$(dpkg --print-architecture).deb" \
    && dpkg -i /tmp/rclone.deb && rm /tmp/rclone.deb \
    && rm -rf /var/lib/apt/lists/* \
    && mkdir -p /run/sshd /root/.ssh /data /dest \
    && printf 'PermitRootLogin prohibit-password\nPasswordAuthentication no\nMaxStartups 100:30:200\nMaxSessions 100\n' > /etc/ssh/sshd_config.d/bench.conf \
    && printf 'Host *\n  StrictHostKeyChecking no\n  UserKnownHostsFile /dev/null\n  LogLevel ERROR\n' > /root/.ssh/config
CMD ["/usr/sbin/sshd", "-D", "-e"]
