GO      ?= go
VERSION ?= dev
BIN     ?= bin/keepalive

.PHONY: check fmt-check vet test test-release build app test-app docs snapshot release

## check: formatting, vet for every target OS, race-enabled tests and release checks
check: fmt-check vet test test-release

fmt-check:
	@out="$$(gofmt -l .)"; if [ -n "$$out" ]; then echo "gofmt needed:"; echo "$$out"; exit 1; fi

vet:
	GOOS=darwin $(GO) vet ./...
	GOOS=linux $(GO) vet ./...
	GOOS=windows $(GO) vet ./...

test:
	$(GO) test -race ./...

test-release:
	python3 scripts/release_test.py

build:
	$(GO) build -ldflags "-X main.version=$(VERSION)" -o $(BIN) ./cmd/keepalive

## app: the macOS menu bar app in bin/KeepAlive.app, for this Mac's processor
## (KEEPALIVE_SIGN=0 skips the Developer ID; macOS then asks for the
## permissions again after every build)
app: build
	KEEPALIVE_APP_ARCHS=$$(uname -m) KEEPALIVE_NOTARIZE=0 ./scripts/macos-app.sh $(BIN) $(VERSION) $(dir $(BIN))

## test-app: the tests of the menu bar app, against this keepalive (macOS only)
test-app: build
	KEEPALIVE_TEST_CORE="$(abspath $(BIN))" swift test --package-path macos

## docs: man pages in man/ and shell completions in docs/completions/
docs:
	$(GO) run ./cmd/gen-docs

## snapshot: every release artifact in dist/; the macOS binary is signed but
## not notarized, and nothing is published (KEEPALIVE_SIGN=0 skips signing)
snapshot:
	KEEPALIVE_NOTARIZE=0 goreleaser release --snapshot --clean

## release: guarded, interactive release of the tagged HEAD; see RELEASING.md
release:
	./scripts/release.sh
