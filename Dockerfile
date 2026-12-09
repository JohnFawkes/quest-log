FROM python:3.15-slim

# Set working directory
WORKDIR /app

# Set env variables to prevent pyc files and buffered output
ENV PYTHONDONTWRITEBYTECODE=1
ENV PYTHONUNBUFFERED=1
ENV DATA_DIR=/data

# Configurable port and timezone
ARG PORT=5000
ENV PORT=${PORT}
ENV TZ=UTC

# Refresh OS packages on every build. Without this, the apt layer below is
# served from the BuildKit/GHA cache indefinitely, so Debian security fixes
# (e.g. OpenSSL / libssl3t64) never reach the image even though the
# Dockerfile runs `apt-get upgrade`. CI passes the build date here.
ARG APT_REFRESH=unknown
RUN echo "${APT_REFRESH}" > /dev/null

# Install curl for healthcheck, apply all pending Debian security updates,
# and fail the build if OpenSSL is still older than the patched release.
ARG MIN_LIBSSL_VERSION=3.5.10-1~deb13u1
RUN apt-get update && apt-get upgrade -y \
    && apt-get install -y --no-install-recommends curl libssl3t64 openssl \
    && installed="$(dpkg-query -W -f='${Version}' libssl3t64)" \
    && echo "libssl3t64 ${installed}" \
    && dpkg --compare-versions "${installed}" ge "${MIN_LIBSSL_VERSION}" \
    && rm -rf /var/lib/apt/lists/*

# Copy requirements and install.
# pip is upgraded first (CVE-2026-1703: path traversal via crafted wheel
# archives) and then removed in the same layer. pip is not needed at runtime,
# and its vendored copies of setuptools/pkg_resources, msgpack, and urllib3
# (declared in pip/_vendor/bom.cdx.json) are flagged by image scanners.
COPY requirements.txt .
RUN pip install --no-cache-dir "pip>=26.0" \
    && pip install --no-cache-dir -r requirements.txt \
    && pip uninstall -y pip

# Bust layer cache when source code changes between builds
ARG COMMIT_SHA=unknown
RUN echo "${COMMIT_SHA}" > /dev/null

# Copy application code
COPY . .

# Create non-root user with a home directory
RUN groupadd -r questlog && useradd -r -g questlog -s /bin/false -d /home/questlog questlog \
    && mkdir -p /home/questlog && chown questlog:questlog /home/questlog

# Create directory for persistent data, uploads, and backups, owned by app user
RUN mkdir -p /data /app/static/uploads /backups \
    && chown -R questlog:questlog /data /app/static/uploads /backups

# Copy entrypoint script
COPY entrypoint.sh /entrypoint.sh
RUN chmod +x /entrypoint.sh

# Expose port
EXPOSE ${PORT}

# Healthcheck using the /health endpoint
HEALTHCHECK --interval=30s --timeout=10s --start-period=15s --retries=3 \
    CMD /bin/sh -c 'curl -sf http://localhost:${PORT:-5000}/health || exit 1'

# Run as non-root user
USER questlog

# Entrypoint runs as questlog; no privilege drop needed
ENTRYPOINT ["/entrypoint.sh"]

# Run with Gunicorn for production-grade performance
CMD ["sh", "-c", "exec gunicorn -w 4 -b 0.0.0.0:${PORT:-5000} --preload app:app"]
