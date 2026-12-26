# The web version and the server are built first. Build from the root of the repository: docker build -f server/Dockerfile .
FROM node:22-slim AS web
WORKDIR /src/web
COPY web/package.json web/package-lock.json ./
RUN npm ci --no-audit --no-fund
COPY rust/windows/themes /src/rust/windows/themes
COPY design/assets/themes /src/design/assets/themes
COPY web .
RUN npm run build

FROM rust:1-alpine AS server
WORKDIR /src/rust
RUN apk add --no-cache musl-dev
COPY rust/Cargo.toml rust/Cargo.lock ./
COPY rust/core/Cargo.toml core/
COPY rust/windows/Cargo.toml windows/
COPY rust/server/Cargo.toml server/
# The libraries in a layer of their own: they are built again only when their versions change. The apps are not needed here.
RUN mkdir core/src windows/src server/src && touch core/src/lib.rs windows/src/lib.rs server/src/lib.rs \
    && echo 'fn main() {}' | tee windows/src/main.rs windows/build.rs > server/src/main.rs \
    && cargo build --locked --profile server -p asterleo-server --bins && rm -r server/src
COPY server/pages /src/server/pages
COPY rust/server server
RUN touch server/src/*.rs && cargo build --locked --profile server -p asterleo-server --bins

# Nothing but the program and the web version: no shell, no libraries, nothing to update.
FROM scratch
COPY --from=server /src/rust/target/server/asterleo-server /bin/asterleo
COPY --from=web /src/web/dist /bin/web
# Whose word counts about the address of a visitor: only a proxy in a private network, so nobody can forge an address to get
# round the limits for signing in. ASTERLEO_UID: it starts as root only to take over the data folder, and goes on without any rights.
ENV PATH=/bin ASTERLEO_DB=/data/asterleo.db ASTERLEO_UID=10001 \
    FORWARDED_ALLOW_IPS=127.0.0.0/8,10.0.0.0/8,172.16.0.0/12,192.168.0.0/16,::1,fc00::/7
VOLUME /data
EXPOSE 8080
HEALTHCHECK CMD ["asterleo", "health"]
ENTRYPOINT ["asterleo"]
