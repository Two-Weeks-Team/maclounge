FROM node:22-bookworm-slim@sha256:c88745c2d38bc82ba20d2bdfdb18423b1d2b8968dbcfc6dbae140044ed14b31e AS web
WORKDIR /web
COPY canvas/package*.json ./
RUN npm ci --no-audit --no-fund
COPY canvas/ ./
RUN npm run build

FROM rust:1-bookworm@sha256:06c6f058ead65e977c85a8efe6896e543d0785db44c185831733b58ec74084cd AS native
RUN apt-get update && apt-get install -y --no-install-recommends python3-venv pkg-config libsqlite3-dev && python3 -m venv /opt/env && /opt/env/bin/pip install maturin==1.16.0
# Python checks the store version while Rust may still have its WAL open.
# Use the same SQLite library for both connections in the Linux image.
ENV LIBSQLITE3_SYS_USE_PKG_CONFIG=1
WORKDIR /src
COPY . .
COPY --from=web /web/dist canvas/dist
RUN /opt/env/bin/maturin build --release --locked --compatibility linux --interpreter /opt/env/bin/python --out /wheel && cargo build --release --locked -p cottaged

FROM python:3.12-slim@sha256:d348349087e79cfc52b4a3eda389c62ff9cee8f71f01cafb9e0f4e3e7eb70c14
COPY requirements.lock /tmp/requirements.lock
RUN pip install --no-cache-dir --require-hashes -r /tmp/requirements.lock && rm /tmp/requirements.lock
COPY --from=native /wheel /wheel
COPY --from=native /src/target/release/cottaged /usr/local/bin/
RUN pip install --no-cache-dir --no-deps /wheel/*.whl && pip check && rm -rf /wheel
# Reopen a live ledger through Python's version check and verify both handles.
RUN python - <<'PY'
import sqlite3
import tempfile
from cottage.core import Core

with tempfile.TemporaryDirectory() as folder:
    first = Core(folder + "/probe.db", "rust")
    assert first.q("SELECT sqlite_version()") == [[sqlite3.sqlite_version]]
    first.q("CREATE TABLE probe(n INTEGER)")
    first.q("INSERT INTO probe VALUES (1)")
    second = Core(first.path, "rust")
    second.q("INSERT INTO probe VALUES (2)")
    assert first.q("SELECT n FROM probe ORDER BY n") == [[1], [2]]
PY
ENV LANGSMITH_TRACING=false LOUNGE_HOME=/tmp/lounge
CMD ["lounge","run","--replay","--fixtures","demo"]
