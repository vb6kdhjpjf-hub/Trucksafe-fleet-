FROM python:3.12-alpine
ENV PYTHONDONTWRITEBYTECODE=1 PYTHONUNBUFFERED=1
WORKDIR /app
RUN addgroup -S scanner && adduser -S -G scanner scanner
COPY app.py /app/app.py
COPY worker.py /app/worker.py
COPY backfill.py /app/backfill.py
USER scanner
EXPOSE 8080
HEALTHCHECK --interval=15s --timeout=4s --start-period=90s --retries=3 CMD python -c "import urllib.request; urllib.request.urlopen('http://127.0.0.1:8080/healthz', timeout=3)"
CMD ["python", "/app/app.py"]
