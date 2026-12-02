ZIG ?= zig

all:
	$(ZIG) build -Doptimize=ReleaseSafe

test:
	$(ZIG) build test

binding-test-python:
	python3 -m unittest discover -s bindings/python/tests -v

binding-test-node:
	node --test bindings/nodejs/zhtml2pdf.test.js

binding-test-php:
	php bindings/php/tests/zhtml2pdf.php

binding-test-ruby:
	ruby bindings/ruby/spec/converter_spec.rb

binding-test-go:
	cd bindings/go && go test ./...

binding-test-rust:
	cd bindings/rust && cargo test

binding-test-java:
	cd bindings/java && mvn test

binding-test-dotnet:
	dotnet run --project bindings/dotnet/ZHtml2Pdf.Tests

integration-test:
	$(ZIG) build integration-test

integration-valgrind:
	$(ZIG) build integration-valgrind

integration-tsan:
	$(ZIG) build integration-test -Dsanitize-thread=true

.PHONY: all test integration-test integration-valgrind integration-tsan binding-test-python binding-test-node binding-test-php binding-test-ruby binding-test-go binding-test-rust binding-test-java binding-test-dotnet clean

clean:
	rm -rf zig-out .zig-cache
