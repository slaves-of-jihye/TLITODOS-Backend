# syntax=docker/dockerfile:1
FROM astral/uv:0.13.7@sha256:96f40d3904aad8d0bd010539001d36c8e2188b981e1334471a90c4a1d93bb490 AS uv
FROM python:3.14.7-slim-bookworm@sha256:82bc3c539b8813ada9d68c63b40158fa002f7f33de9bf3312a3dfdc0620dff56 AS python

FROM python AS dependencies
COPY --from=uv /uv /usr/local/bin/uv
WORKDIR /app
ENV UV_LINK_MODE=copy \
    UV_PYTHON_DOWNLOADS=never
COPY pyproject.toml uv.lock ./
RUN --mount=type=cache,target=/root/.cache/uv \
    uv sync --locked --no-dev --no-install-project --python /usr/local/bin/python

# Jenkins runs the test suite on SQLite here (docker build --target test); the default build skips this stage.
FROM dependencies AS test
RUN --mount=type=cache,target=/root/.cache/uv \
    uv sync --locked --no-install-project --python /usr/local/bin/python
COPY app ./app
COPY tests ./tests
COPY docs ./docs
RUN JWT_SECRET=ci-only-test-signing-key-not-for-production .venv/bin/python -m pytest -q

FROM python AS runtime
ENV PATH="/app/.venv/bin:$PATH" \
    PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    UPLOAD_DIR=/app/uploads \
    FORWARDED_ALLOW_IPS=127.0.0.1
WORKDIR /app
RUN groupadd --gid 10001 app \
    && useradd --uid 10001 --gid 10001 --no-create-home --shell /usr/sbin/nologin app \
    && mkdir /app/uploads \
    && chown 10001:10001 /app/uploads
COPY --from=dependencies /app/.venv /app/.venv
COPY app ./app
USER 10001:10001
EXPOSE 8080
# Uvicorn reads FORWARDED_ALLOW_IPS; deployment supplies only the trusted proxy CIDR.
CMD ["uvicorn", "app.main:app", "--host", "0.0.0.0", "--port", "8080", "--proxy-headers"]
