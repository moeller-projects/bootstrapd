#!/usr/bin/env bats
# tests/cli.bats — bootstrap.sh itself, on a copy of the repository.

load test_helper

setup()
{
  setup_sandbox
  cp -r "$REPO"/{bootstrap.sh,VERSION,lib,modules,files,examples} "$TEST_TMPDIR/"
  cd "$TEST_TMPDIR"
  unset BOOTSTRAP_LIB BOOTSTRAP_MODULES BOOTSTRAP_ROOT
}

teardown()
{
  teardown_sandbox
}

@test "every script that docs tell people to run is executable" {
  local f
  for f in bootstrap.sh kickstart.sh pipelines/{ci,doctor,e2e,lint,lint-docs,lint-yml,release,test}.sh; do
    [[ -x "$REPO/$f" ]] || { echo "not executable: $f" >&2; return 1; }
  done
}

@test "documented flags are accepted" {
  local flag
  for flag in --verbose -v --debug --dry-run --safe --force --upgrade --interactive -y; do
    ./bootstrap.sh "$flag" version
  done
  ./bootstrap.sh -h | grep -q '^Usage:'
  ./bootstrap.sh --help | grep -q '^Usage:'
  [[ "$(./bootstrap.sh --version)" == "bootstrapd $(cat VERSION)"* ]]
}

@test "unknown flags, stray arguments, and missing values are errors" {
  refute ./bootstrap.sh --nope
  refute ./bootstrap.sh status extra
  refute ./bootstrap.sh apply --only
}

@test "backup works from any directory, is private, and restores" {
  echo 'TAILSCALE_AUTH_KEY=secret' >bootstrap.conf
  echo 'status=ok' >state/10-base.state
  mkdir elsewhere
  cd elsewhere
  ../bootstrap.sh backup out
  local file
  file="$(echo out/*.tgz)"
  [[ "$(stat -c '%a' "$file")" == "600" ]]
  rm ../state/10-base.state
  ../bootstrap.sh restore "$file"
  [[ -f ../state/10-base.state ]]
}

@test "restore refuses an archive with other files in it" {
  mkdir evil
  echo x >evil/passwd
  tar -czf evil.tgz evil
  refute ./bootstrap.sh restore evil.tgz
}

@test "update hands its flags to the new version" {
  printf '#!/usr/bin/env bash\necho "NEW $*"\n' >new.sh
  # Stands in for git pull: replaces the framework while it is running.
  mkdir bin .git
  printf '#!/usr/bin/env bash\ncp "%s/new.sh" "%s/bootstrap.sh.tmp" && mv "%s/bootstrap.sh.tmp" "%s/bootstrap.sh"\n' \
    "$PWD" "$PWD" "$PWD" "$PWD" >bin/git
  chmod +x bin/git
  run env PATH="$PWD/bin:$PATH" bash ./bootstrap.sh update -y --only 10-base
  [[ "$output" == *"NEW apply --upgrade -y --only 10-base"* ]]
}

@test "update applies nothing if git pull fails" {
  mkdir bin .git
  printf '#!/bin/sh\nexit 1\n' >bin/git
  chmod +x bin/git
  run env PATH="$PWD/bin:$PATH" bash ./bootstrap.sh update -y --only 10-base
  [[ "$status" -ne 0 && "$output" == *"git pull failed; nothing was applied"* ]]
  [[ "$output" != *"apply"*"module 10-base"* ]]
}

@test "release contains tracked files only" {
  git clone -q "$REPO" clone
  cp "$REPO/pipelines/release.sh" clone/pipelines/release.sh
  cd clone
  echo secret >bootstrap.conf
  mkdir -p state
  echo secret >state/bootstrap.log
  bash pipelines/release.sh "$TEST_TMPDIR/out"
  tar -tzf "$TEST_TMPDIR"/out/*.tar.gz >"$TEST_TMPDIR/list"
  grep -qx 'bootstrap.sh' "$TEST_TMPDIR/list"
  refute grep -E '^(\./)?(bootstrap\.conf|state/bootstrap\.log)$' "$TEST_TMPDIR/list"
}

@test "a release needs a tag that matches VERSION" {
  git clone -q "$REPO" clone
  cp "$REPO"/{VERSION,CHANGELOG.md} clone/
  cp "$REPO/pipelines/release.sh" clone/pipelines/release.sh
  cd clone
  RELEASE_TAG="v$(cat VERSION)" bash pipelines/release.sh "$TEST_TMPDIR/out"
  RELEASE_TAG=v0.0.1 refute bash pipelines/release.sh "$TEST_TMPDIR/out"
}
