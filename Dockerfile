FROM python:3.12-slim

LABEL org.opencontainers.image.title="Lumetto" \
      org.opencontainers.image.description="Calm, local-first productivity workspace unifying Calendar, Reminders, Trello, and optional Markdown/Obsidian meeting prep" \
      org.opencontainers.image.source="https://github.com/Dukko/lumetto" \
      org.opencontainers.image.licenses="MIT"

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    LUMETTO_DATA_DIR=/data

WORKDIR /app

COPY pyproject.toml ./
RUN pip install --no-cache-dir \
    "fastapi>=0.115,<1.0" \
    "uvicorn[standard]>=0.30,<1.0" \
    "httpx>=0.27,<1.0" \
    "python-dotenv>=1.0,<2.0"

COPY server ./server
COPY web ./web

RUN useradd -m -u 1000 lumetto \
    && mkdir -p /data \
    && chown -R lumetto:lumetto /app /data

USER lumetto

EXPOSE 8430

HEALTHCHECK --interval=30s --timeout=5s --start-period=10s --retries=3 \
  CMD python -c "import urllib.request; urllib.request.urlopen('http://127.0.0.1:8430/api/v1/health', timeout=3)" || exit 1

CMD ["uvicorn", "server.main:app", "--host", "0.0.0.0", "--port", "8430"]
