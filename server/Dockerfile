# The web version is made first. Build from the root of the repository: docker build -f server/Dockerfile .
FROM node:25-slim AS web
WORKDIR /src/web
COPY web/package.json web/package-lock.json ./
RUN npm ci --no-audit --no-fund
COPY rust/windows/themes /src/rust/windows/themes
COPY design/assets/themes /src/design/assets/themes
COPY web .
RUN npm run build

FROM python:3.13-slim
WORKDIR /srv
COPY server/requirements.txt .
RUN pip install --no-cache-dir --require-hashes -r requirements.txt
COPY server/app app
COPY server/tools tools
COPY --from=web /src/web/dist web
# Whose word counts about the address of a visitor: only a proxy in a private network, so nobody can forge an address to get
# round the limits for signing in.
ENV RUNLEO_DB=/data/runleo.db PYTHONUNBUFFERED=1 PYTHONDONTWRITEBYTECODE=1 \
    FORWARDED_ALLOW_IPS=127.0.0.0/8,10.0.0.0/8,172.16.0.0/12,192.168.0.0/16,::1,fc00::/7
RUN useradd --uid 10001 --no-create-home --shell /usr/sbin/nologin runleo
VOLUME /data
EXPOSE 8080
HEALTHCHECK CMD python -c "import urllib.request as u; u.urlopen('http://127.0.0.1:8080/api/health')"
# It starts as root only to take over a data folder from an earlier version, and goes on without any rights.
CMD ["sh", "-c", "umask 077; [ $(id -u) != 0 ] || { chown -R runleo:runleo /data && set -- setpriv --reuid=runleo --regid=runleo --clear-groups --no-new-privs --bounding-set=-all; }; exec \"$@\" uvicorn app.main:app --host 0.0.0.0 --port 8080 --timeout-graceful-shutdown 5 --ws-max-size 1024 --proxy-headers", "start"]
