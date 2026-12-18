SHELL := /bin/sh
PREFIX ?= $(HOME)/.local
NAME := skydive-mac-cli
BINDIR ?= $(PREFIX)/bin
ARCH := $(shell uname -m)
FLAGS := -swift-version 5 -O
SRC := $(wildcard Sources/*.swift)
.PHONY: all test check live install universal
all: live-mac

build bin:
	mkdir -p $@

build/$(NAME): $(SRC) | build
	xcrun swiftc $(FLAGS) -target $(ARCH)-apple-macosx14.0 $(SRC) -o $@

build/$(NAME)-%: $(SRC) | build
	xcrun swiftc $(FLAGS) -target $*-apple-macosx14.0 $(SRC) -o $@

universal: bin/$(NAME)

bin/$(NAME): build/$(NAME)-arm64 build/$(NAME)-x86_64 | bin
	xcrun lipo -create $^ -output $@
	codesign --force --sign - --identifier io.github.pallavag.$(NAME) $@
	codesign --verify --strict --all-architectures $@

build/title-tests: tests/TitleReplyTests.swift $(filter-out Sources/main.swift,$(SRC)) | build
	xcrun swiftc -swift-version 5 -warnings-as-errors $^ -o $@

test: build/$(NAME) build/title-tests
	/bin/sh tests/cli.sh $<
	./build/title-tests

check: build/$(NAME)
	$< --check

live: build/$(NAME)
	$< --setup
	$< --timing --demo
	sleep 1
	$< --timing --shortcut --demo
	sleep 2
	$< --timing --panel --demo

install: build/$(NAME)
	install -d "$(DESTDIR)$(BINDIR)"
	install -m 755 $< "$(DESTDIR)$(BINDIR)/$(NAME)"

include Phone/Phone.mk
