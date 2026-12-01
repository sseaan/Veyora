# syntax=docker/dockerfile:1
# Veyora sync server: single static binary, SQLite on a mounted volume.
FROM golang:1.27-alpine AS build

WORKDIR /src
# Cache module downloads separately from source changes.
COPY go.mod go.sum ./
RUN go mod download

COPY . .
RUN CGO_ENABLED=0 GOOS=linux go build \
      -trimpath \
      -ldflags="-s -w" \
      -o /out/veyora-server ./services/sync-server

FROM gcr.io/distroless/static-debian12:nonroot

COPY --from=build /out/veyora-server /usr/local/bin/veyora-server

ENV VEYORA_DATA_DIR=/data \
    VEYORA_LISTEN=0.0.0.0:8787

VOLUME ["/data"]
EXPOSE 8787

USER nonroot:nonroot
ENTRYPOINT ["/usr/local/bin/veyora-server"]
CMD ["serve"]
