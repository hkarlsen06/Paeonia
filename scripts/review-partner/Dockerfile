FROM swift:6.3-noble-slim
RUN apt-get update && apt-get install -y --no-install-recommends python3 ca-certificates && rm -rf /var/lib/apt/lists/*
WORKDIR /app
COPY --chown=10001:10001 Partner serve ./
COPY --chown=10001:10001 assets ./assets
USER 10001:10001
WORKDIR /state
ENTRYPOINT ["/app/serve"]
CMD ["serve"]
