ZIG ?= zig
PYTHON ?= python3
ZIG_TEST_FLAGS ?=
TEST_REPORT = $(PYTHON) tests/reporting.py

all:
	$(ZIG) build -Doptimize=ReleaseSafe

test:
	@$(TEST_REPORT) unit -- $(ZIG) build test $(ZIG_TEST_FLAGS)
	@$(PYTHON) tests/test_production_quality.py

binding-test-python:
	@$(TEST_REPORT) bindings/python -- $(PYTHON) -m unittest discover -s bindings/python/tests -v

binding-test-node:
	@$(TEST_REPORT) bindings/node -- node --test bindings/nodejs/zhtml2pdf.test.js

binding-test-php:
	@$(TEST_REPORT) bindings/php -- php bindings/php/tests/zhtml2pdf.php

binding-test-ruby:
	@$(TEST_REPORT) bindings/ruby -- ruby bindings/ruby/spec/converter_spec.rb

binding-test-go:
	@cd bindings/go && $(PYTHON) ../../tests/reporting.py bindings/go -- go test ./...

binding-test-rust:
	@cd bindings/rust && $(PYTHON) ../../tests/reporting.py bindings/rust -- cargo test

binding-test-java:
	@cd bindings/java && $(PYTHON) ../../tests/reporting.py bindings/java -- mvn test

binding-test-dotnet:
	@$(TEST_REPORT) bindings/dotnet -- dotnet run --project bindings/dotnet/ZHtml2Pdf.Tests

binding-test-native:
	@$(ZIG) build -Dcpu=baseline $(ZIG_TEST_FLAGS)
	@$(TEST_REPORT) bindings/native -- $(PYTHON) bindings/tests/test_native.py

binding-test-fake:
	@$(TEST_REPORT) bindings/fake -- $(PYTHON) bindings/tests/test_native.py --fake

integration-test:
	@$(TEST_REPORT) integration -- $(ZIG) build integration-test $(ZIG_TEST_FLAGS)

integration-valgrind:
	@$(TEST_REPORT) integration/valgrind -- $(ZIG) build integration-valgrind -Dcpu=baseline $(ZIG_TEST_FLAGS)

integration-tsan:
	@$(TEST_REPORT) integration/tsan -- $(ZIG) build integration-test -Dsanitize-thread=true $(ZIG_TEST_FLAGS)

production-test:
	@$(TEST_REPORT) production -- $(ZIG) build integration-test -Dintegration-test-filter="production worker" $(ZIG_TEST_FLAGS)

production-fuzz:
	@$(TEST_REPORT) fuzz -- $(PYTHON) tests/production_quality.py fuzz --samples 1000

production-soak:
	@$(TEST_REPORT) soak -- $(PYTHON) tests/production_quality.py soak --samples 10000

production-visual:
	@$(TEST_REPORT) visual -- $(PYTHON) tests/production_quality.py visual

production-memory:
	@$(TEST_REPORT) memory/supervisor -- $(ZIG) build production-valgrind prism -Dcpu=baseline $(ZIG_TEST_FLAGS)
	@$(TEST_REPORT) memory/native -- $(PYTHON) tests/production_quality.py memory

.PHONY: all test integration-test integration-valgrind integration-tsan production-test production-fuzz production-soak production-visual production-memory binding-test-python binding-test-node binding-test-php binding-test-ruby binding-test-go binding-test-rust binding-test-java binding-test-dotnet binding-test-native binding-test-fake clean

clean:
	rm -rf zig-out .zig-cache
