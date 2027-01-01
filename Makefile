.PHONY: build app install test icon clean

build:
	swift build -c release

app:
	scripts/bundle.sh

# Copies the app to /Applications and links the `kiln` launcher into /usr/local/bin.
install: app
	rm -rf /Applications/Kiln.app
	cp -R build/Kiln.app /Applications/Kiln.app
	mkdir -p /usr/local/bin && ln -sf "$(CURDIR)/bin/kiln" /usr/local/bin/kiln || echo "could not link kiln into /usr/local/bin"

test:
	swift build -c release --product kiln-selftest
	.build/release/kiln-selftest

icon:
	scripts/make-icon.sh

clean:
	rm -rf .build build
