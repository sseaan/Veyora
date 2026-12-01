SHELL := /bin/bash

GO ?= go
DEVELOPER_DIR ?= /Applications/Xcode.app/Contents/Developer
export DEVELOPER_DIR

.PHONY: all test test-go fmt vet fixtures server-build server-run docker-build clean

all: fmt vet test

test: test-go

test-go:
	$(GO) test ./...

fmt:
	$(GO) fmt ./...
	gofmt -l -w internal services tests/fixtures/gen

vet:
	$(GO) vet ./...

fixtures:
	$(GO) run tests/fixtures/gen/main.go

server-build:
	$(GO) build -trimpath -o bin/veyora-server ./services/sync-server

server-run: server-build
	./bin/veyora-server serve

docker-build:
	docker build -t veyora-server:dev .

clean:
	rm -rf bin
