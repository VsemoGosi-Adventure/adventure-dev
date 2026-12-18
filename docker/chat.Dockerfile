FROM golang:1.26-alpine AS builder

WORKDIR /build
COPY go.mod go.sum ./
RUN go mod download
RUN CGO_ENABLED=0 go install -tags "no_mysql no_mssql no_clickhouse no_sqlite3 no_libsql no_vertica no_ydb" github.com/pressly/goose/v3/cmd/goose@v3.29.0
COPY . ./
RUN CGO_ENABLED=0 go build -trimpath -o /build/chat ./cmd/chat

FROM alpine:3.20

WORKDIR /app
RUN apk add --no-cache ca-certificates tzdata wget && adduser -D -u 1001 appuser
COPY --from=builder /build/chat /app/chat
COPY --from=builder /go/bin/goose /usr/local/bin/goose
COPY --from=builder /build/migrations /app/migrations
COPY --from=builder /build/docker-entrypoint.sh /app/docker-entrypoint.sh
RUN sed -i 's/\r$//' /app/docker-entrypoint.sh && chmod +x /app/docker-entrypoint.sh

USER appuser
EXPOSE 8080
HEALTHCHECK --interval=10s --timeout=3s --start-period=5s --retries=8 \
  CMD wget --quiet --spider http://127.0.0.1:8080/health || exit 1
ENTRYPOINT ["/app/docker-entrypoint.sh"]
