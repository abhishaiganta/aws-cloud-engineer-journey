FROM python:3.12-slim

# Commit SHA baked in by the pipeline; /health reports it so the smoke test can
# prove the new image (not a cached old one) is what's answering.
ARG GIT_SHA=local
ENV GIT_SHA=${GIT_SHA} \
    PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1

WORKDIR /app
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt

# RDS CA bundle so the app talks to MySQL over verified TLS.
ADD https://truststore.pki.rds.amazonaws.com/global/global-bundle.pem /app/rds-global-bundle.pem

COPY app.py rets_property_sample.csv ./

# Run as an unprivileged user, not root.
RUN chmod 644 /app/rds-global-bundle.pem && useradd --system --uid 10001 --no-create-home appuser
USER 10001

EXPOSE 8080
# gunicorn instead of the Flask dev server: 2 worker processes, logs to stdout (-> CloudWatch).
CMD ["gunicorn", "-b", "0.0.0.0:8080", "-w", "2", "--timeout", "30", "--access-logfile", "-", "--worker-tmp-dir", "/dev/shm", "app:app"]
