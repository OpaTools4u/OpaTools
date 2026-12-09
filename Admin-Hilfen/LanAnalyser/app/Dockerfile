# Für den späteren 24/7-Server (Linux). Auf dem Windows-Notebook bitte start.bat nutzen,
# weil Docker Desktop hinter NAT läuft und das Heimnetz nicht direkt sieht.
FROM python:3.12-slim
RUN apt-get update && apt-get install -y --no-install-recommends iputils-ping iproute2 \
    && rm -rf /var/lib/apt/lists/*
WORKDIR /app
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt
COPY lananalyser ./lananalyser
COPY web ./web
VOLUME /app/data
EXPOSE 8470
CMD ["python", "-m", "lananalyser", "--host", "0.0.0.0", "--no-browser"]
