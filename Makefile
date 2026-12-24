.PHONY: help lint test e2e ci doctor release clean

SHELL := /usr/bin/env bash

help:
	@echo 'bootstrapd targets:'
	@echo '  make lint      - run pipelines/lint.sh (shellcheck + shfmt)'
	@echo '  make test      - run pipelines/test.sh (bats)'
	@echo '  make e2e       - full installs in VMs (needs KVM), via pipelines/e2e.sh'
	@echo '  make doctor    - run pipelines/doctor.sh'
	@echo '  make release   - build a versioned tarball via pipelines/release.sh'
	@echo '  make ci        - run lint, test, doctor, and the docs checks (not e2e)'
	@echo '  make clean     - remove state logs and tmp files'

lint:
	./pipelines/lint.sh

test:
	./pipelines/test.sh

doctor:
	sudo ./pipelines/doctor.sh

release:
	./pipelines/release.sh release

ci:
	./pipelines/ci.sh

e2e:
	./pipelines/e2e.sh

clean:
	./bootstrap.sh clean
