FROM node:22-bookworm-slim AS web
WORKDIR /web
COPY canvas/package*.json ./
RUN npm ci --no-audit --no-fund
COPY canvas/ ./
RUN npm run build

FROM rust:1-bookworm AS native
RUN apt-get update && apt-get install -y --no-install-recommends python3-venv && python3 -m venv /opt/env && /opt/env/bin/pip install 'maturin>=1.8,<2'
WORKDIR /src
COPY . .
COPY --from=web /web/dist canvas/dist
RUN /opt/env/bin/maturin build --release --locked --interpreter /opt/env/bin/python --out /wheel && cargo build --release --locked -p cottaged

FROM python:3.12-slim
COPY --from=native /wheel /wheel
COPY --from=native /src/target/release/cottaged /usr/local/bin/
RUN pip install --no-cache-dir /wheel/*.whl && rm -rf /wheel
ENV LANGSMITH_TRACING=false LOUNGE_HOME=/tmp/lounge LOUNGE_SANDBOX=container
CMD ["lounge","run","--replay","--fixtures","demo"]
