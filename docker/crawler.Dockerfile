FROM golang:1.26-alpine AS builder

WORKDIR /build
COPY go.mod go.sum ./
RUN go mod download
COPY . ./
RUN CGO_ENABLED=0 go build -trimpath -o /out/crawler ./cmd

FROM alpine:3.24

RUN apk add --no-cache ca-certificates && adduser -D -u 1001 appuser
COPY --from=builder /out/crawler /usr/local/bin/crawler
USER appuser
ENTRYPOINT ["/usr/local/bin/crawler"]
