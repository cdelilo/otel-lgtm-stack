FROM busybox:1.37.0-musl AS tools
FROM otel/opentelemetry-collector-contrib:0.165.0
COPY --from=tools /bin/busybox /usr/local/bin/busybox
COPY --from=tools --chown=10001:10001 /home /state
