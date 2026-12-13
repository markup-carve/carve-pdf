SHELL := /bin/bash
PREFIX ?= $(HOME)/.local
BINDIR := $(PREFIX)/bin
HERE := $(patsubst %/,%,$(dir $(abspath $(lastword $(MAKEFILE_LIST)))))
LINK := $(BINDIR)/crv2pdf

.DEFAULT_GOAL := help
.PHONY: help check deps install uninstall test

help: ## Show available targets
	@grep -hE '^[a-z]+:.*##' $(MAKEFILE_LIST) | awk 'BEGIN{FS=":.*## "}{printf "  make %-10s %s\n", $$1, $$2}'
	@echo "  (override install location with PREFIX=/usr/local)"

check: ## Verify dependencies (fatal only if no renderer backend resolves an engine)
	@ok=1; \
	echo "required:"; \
	php_ok=0; node_ok=0; \
	if command -v php >/dev/null 2>&1 && php_v=$$(php "$(HERE)/lib/render.php" --probe 2>/dev/null); then php_ok=1; fi; \
	if command -v node >/dev/null 2>&1 && node_v=$$(node "$(HERE)/lib/render.mjs" --probe 2>/dev/null); then node_ok=1; fi; \
	if [ $$php_ok -eq 1 ] || [ $$node_ok -eq 1 ]; then \
		echo "  renderer:             $$([ $$php_ok -eq 1 ] && echo -n 'php ')$$([ $$node_ok -eq 1 ] && echo -n 'js')"; \
		pins="$(HERE)/engine-pins.json"; \
		if [ $$php_ok -eq 1 ]; then \
			pin=$$(php -r 'echo json_decode(file_get_contents($$argv[1]), true)["carve-php"] ?? "";' "$$pins"); \
			if [ "$$php_v" = "$$pin" ]; then echo "  carve-php:            $$php_v"; \
			else echo "  WARN carve-php:       $$php_v, but engine-pins.json pins $$pin - run 'make deps'"; fi; \
		fi; \
		if [ $$node_ok -eq 1 ]; then \
			pin=$$(node -p 'require(process.argv[1])["carve-js"] ?? ""' "$$pins"); \
			if [ "$$node_v" = "$$pin" ]; then echo "  carve-js:             $$node_v"; \
			else echo "  WARN carve-js:        $$node_v, but engine-pins.json pins $$pin - run 'make deps'"; fi; \
		fi; \
	else \
		echo "  MISSING renderer:     no Carve engine resolves - nothing can be rendered"; \
		echo "                        'make deps' installs the pinned engines into _deps/"; \
		if command -v php >/dev/null 2>&1; then \
			echo "                        php is on PATH but no autoloader provides MarkupCarve\\Carve"; \
			echo "                        composer require markup-carve/carve-php:^0.2"; \
		fi; \
		if command -v node >/dev/null 2>&1; then \
			echo "                        node is on PATH but @markup-carve/carve was not found"; \
			echo "                        npm install @markup-carve/carve@^0.2"; \
		fi; \
		[ $$php_ok -eq 1 ] || [ $$node_ok -eq 1 ] || command -v php >/dev/null 2>&1 || command -v node >/dev/null 2>&1 || \
			echo "                        neither php nor node is on PATH"; \
		ok=0; \
	fi; \
	echo "optional:"; \
	command -v python3 >/dev/null 2>&1 && echo "  python3:              yes" || echo "  WARN python3:         missing - no HTML or PDF output (md/txt still work)"; \
	python3 -c 'import pygments' 2>/dev/null && echo "  pygments:             yes" || echo "  WARN pygments:        missing - code fences render unhighlighted (pip install Pygments)"; \
	python3 -c 'import websocket' 2>/dev/null && echo "  websocket-client:     yes" || echo "  WARN websocket-client: missing - no PDF output (pip install websocket-client)"; \
	if [ -n "$$CHROME_BIN" ] || command -v google-chrome >/dev/null 2>&1 || command -v google-chrome-stable >/dev/null 2>&1 || command -v chromium >/dev/null 2>&1 || command -v chromium-browser >/dev/null 2>&1 || command -v chrome >/dev/null 2>&1; then \
		echo "  chrome:               yes"; \
	else echo "  WARN chrome:          missing - no PDF output (HTML/md/txt still work; set \$$CHROME_BIN)"; fi; \
	command -v inotifywait >/dev/null 2>&1 && echo "  inotifywait:          yes" || echo "  WARN inotifywait:     missing - --watch falls back to polling (slower, still works)"; \
	python3 "$(HERE)/lib/assets.py" 2>/dev/null || echo "  WARN client libraries: could not be checked (needs python3)"; \
	echo "  WARN @terrastruct/d2: unsupported in offline file: print pages"; \
	[ $$ok -eq 1 ] || { echo "check failed: no renderer backend resolves a Carve engine"; exit 1; }

deps: ## Install the engines engine-pins.json names into _deps/ (php and js)
	@pins="$(HERE)/engine-pins.json"; any=0; \
	if command -v composer >/dev/null 2>&1; then \
		pin=$$(php -r 'echo json_decode(file_get_contents($$argv[1]), true)["carve-php"];' "$$pins"); \
		mkdir -p "$(HERE)/_deps/php"; \
		composer require --working-dir="$(HERE)/_deps/php" "markup-carve/carve-php:$$pin" --no-interaction --no-progress --quiet \
			|| { echo "deps: composer could not install carve-php $$pin"; exit 1; }; \
		echo "  carve-php $$pin -> _deps/php"; any=1; \
	else echo "  skip carve-php: composer is not on PATH"; fi; \
	if command -v npm >/dev/null 2>&1; then \
		pin=$$(node -p 'require(process.argv[1])["carve-js"]' "$$pins"); \
		mkdir -p "$(HERE)/_deps/js"; \
		[ -f "$(HERE)/_deps/js/package.json" ] || echo '{"private":true}' > "$(HERE)/_deps/js/package.json"; \
		npm install --prefix "$(HERE)/_deps/js" "@markup-carve/carve@$$pin" --no-audit --no-fund --silent \
			|| { echo "deps: npm could not install carve-js $$pin"; exit 1; }; \
		echo "  carve-js $$pin -> _deps/js"; any=1; \
	else echo "  skip carve-js: npm is not on PATH"; fi; \
	[ $$any -eq 1 ] || { echo "deps: neither composer nor npm is on PATH"; exit 1; }; \
	[ -z "$$CARVE_PHP_AUTOLOAD" ] || echo "  WARN CARVE_PHP_AUTOLOAD is set and wins over _deps/php"; \
	[ -z "$$CARVE_JS" ] || echo "  WARN CARVE_JS is set and wins over _deps/js"; \
	[ ! -f "$(HERE)/vendor/autoload.php" ] || echo "  WARN $(HERE)/vendor/ is loaded before _deps/php"; \
	[ ! -d "$(HERE)/node_modules/@markup-carve/carve" ] || echo "  WARN $(HERE)/node_modules/ is loaded before _deps/js"

install: check ## Symlink crv2pdf onto PATH (PREFIX overridable)
	@mkdir -p "$(BINDIR)"
	@ln -sf "$(HERE)/crv2pdf.sh" "$(LINK)"
	@echo "installed: $(LINK) -> $(HERE)/crv2pdf.sh"
	@case ":$$PATH:" in *":$(BINDIR):"*) ;; *) echo "note: $(BINDIR) is not on PATH - add it to use 'crv2pdf' directly";; esac

uninstall: ## Remove the symlink
	@rm -f "$(LINK)" && echo "removed: $(LINK)"

test: ## Run the test harness
	@./tests/test.sh
