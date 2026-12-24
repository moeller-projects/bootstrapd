#!/usr/bin/env bash
# pipelines/_lib.sh — shared helpers for all pipeline scripts.
set -Eeuo pipefail

# Resolve the repo root (parent of this file's directory).
PIPELINES_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$PIPELINES_DIR/.." && pwd)"
export PIPELINES_DIR REPO_ROOT

# Local tool install — populate $REPO_ROOT/pipelines/.tools/ on demand.
TOOLS_DIR="$PIPELINES_DIR/.tools"
mkdir -p "$TOOLS_DIR"

# Add local tool dir + user's pip/npm bins to PATH so command -v finds them.
export PATH="$TOOLS_DIR:$HOME/.local/bin:$PATH"

# ANSI colour helpers (only when stderr is a TTY).
if [[ -t 2 ]]; then
  _C_RED=$'\033[31m'
  _C_GRN=$'\033[32m'
  _C_YEL=$'\033[33m'
  _C_BLU=$'\033[34m'
  _C_DIM=$'\033[2m'
  _C_RST=$'\033[0m'
else
  _C_RED="" _C_GRN="" _C_YEL="" _C_BLU="" _C_DIM="" _C_RST=""
fi

step()
{
  printf '%s==>%s %s\n' "$_C_BLU" "$_C_RST" "$*" >&2
}
ok()
{
  printf '%s  ok%s  %s\n' "$_C_GRN" "$_C_RST" "$*" >&2
}
warn()
{
  printf '%s warn%s %s\n' "$_C_YEL" "$_C_RST" "$*" >&2
}
err()
{
  printf '%s err%s  %s\n' "$_C_RED" "$_C_RST" "$*" >&2
}
dim()
{
  printf '%s      %s%s\n' "$_C_DIM" "$*" "$_C_RST" >&2
}

die()
{
  err "$@"
  exit 1
}

# tool_path TOOL
# Echo the absolute path to TOOL, downloading it into TOOLS_DIR if needed.
# Supported tools: shellcheck, shfmt, bats, yamllint, markdownlint.
tool_path()
{
  local tool="$1"
  case "$tool" in
    shellcheck)
      if command -v shellcheck >/dev/null 2>&1; then
        command -v shellcheck
        return
      fi
      _install_shellcheck
      ;;
    shfmt)
      if command -v shfmt >/dev/null 2>&1; then
        command -v shfmt
        return
      fi
      _install_shfmt
      ;;
    bats)
      if command -v bats >/dev/null 2>&1; then
        command -v bats
        return
      fi
      _install_bats
      ;;
    yamllint)
      if command -v yamllint >/dev/null 2>&1; then
        command -v yamllint
        return
      fi
      _install_yamllint
      ;;
    markdownlint)
      if command -v markdownlint >/dev/null 2>&1; then
        command -v markdownlint
        return
      fi
      _install_markdownlint
      ;;
    *)
      die "unknown tool: $tool"
      ;;
  esac
}

# fetch URL SHA256 FILE — downloads a pinned file.
fetch()
{
  curl -fsSL --retry 5 "$1" -o "$3" || die "download failed: $1"
  echo "$2  $3" | sha256sum --check --quiet - >&2 || die "wrong checksum: $1"
}

_install_shellcheck()
{
  local dest="$TOOLS_DIR/shellcheck" version=v0.10.0 arch sum tmp
  if [[ ! -x "$dest" ]]; then
    step "installing shellcheck into $TOOLS_DIR"
    arch="$(uname -m)"
    case "$arch" in
      x86_64) sum=6c881ab0698e4e6ea235245f22832860544f17ba386442fe7e9d629f8cbedf87 ;;
      aarch64) sum=324a7e89de8fa2aed0d0c28f3dab59cf84c6d74264022c00c22af665ed1a09bb ;;
      *) die "no pinned shellcheck for $arch" ;;
    esac
    tmp="$(mktemp -d)"
    fetch "https://github.com/koalaman/shellcheck/releases/download/$version/shellcheck-$version.linux.$arch.tar.xz" \
      "$sum" "$tmp/sc.tar.xz"
    tar -xJf "$tmp/sc.tar.xz" -C "$tmp"
    install -m 0755 "$tmp/shellcheck-$version/shellcheck" "$dest"
    rm -rf "$tmp"
  fi
  printf '%s\n' "$dest"
}

_install_shfmt()
{
  local dest="$TOOLS_DIR/shfmt" version=v3.10.0 arch sum
  if [[ ! -x "$dest" ]]; then
    step "installing shfmt into $TOOLS_DIR"
    arch="$(uname -m)"
    case "$arch" in
      x86_64) arch=amd64 sum=1f57a384d59542f8fac5f503da1f3ea44242f46dff969569e80b524d64b71dbc ;;
      aarch64) arch=arm64 sum=9d23013d56640e228732fd2a04a9ede0ab46bc2d764bf22a4a35fb1b14d707a8 ;;
      *) die "no pinned shfmt for $arch" ;;
    esac
    fetch "https://github.com/mvdan/sh/releases/download/$version/shfmt_${version}_linux_$arch" "$sum" "$dest.part"
    chmod 0755 "$dest.part"
    mv -- "$dest.part" "$dest"
  fi
  printf '%s\n' "$dest"
}

_install_bats()
{
  local prefix="$TOOLS_DIR/bats-prefix" version=1.14.0 tmp
  local dest="$TOOLS_DIR/bats"
  if [[ ! -x "$prefix/bin/bats" ]]; then
    step "installing bats into $prefix"
    tmp="$(mktemp -d)"
    fetch "https://github.com/bats-core/bats-core/archive/refs/tags/v$version.tar.gz" \
      bb537b70b15b732f6d8827dd6578e3d8ce166636ce1f18ea9a074184fcce9177 "$tmp/bats.tgz"
    tar -xzf "$tmp/bats.tgz" -C "$tmp"
    bash "$tmp/bats-core-$version/install.sh" "$prefix" >/dev/null
    rm -rf "$tmp"
  fi
  cat >"$dest" <<EOF
#!/usr/bin/env bash
exec "$prefix/bin/bats" "\$@"
EOF
  chmod 0755 "$dest"
  printf '%s\n' "$dest"
}

_install_yamllint()
{
  local pip_cmd=()
  if command -v pip3 >/dev/null 2>&1; then
    pip_cmd=(pip3)
  elif command -v python3 >/dev/null 2>&1 && python3 -m pip --version >/dev/null 2>&1; then
    pip_cmd=(python3 -m pip)
  else
    die "pip3/python3-pip not available; install yamllint manually"
  fi
  step "installing yamllint via ${pip_cmd[*]} --user"
  "${pip_cmd[@]}" install --user --break-system-packages --quiet yamllint==1.38.0 || die "pip install yamllint failed"
  hash -r
  command -v yamllint || die "yamllint not on PATH after install"
}

_install_markdownlint()
{
  local prefix="$TOOLS_DIR/markdownlint"
  local bin="$prefix/node_modules/.bin/markdownlint"
  if [[ ! -x "$bin" ]]; then
    step "installing markdownlint-cli into $prefix"
    mkdir -p "$prefix"
    npm install --prefix "$prefix" markdownlint-cli@0.50.1 >/dev/null 2>&1 || die "npm install markdownlint-cli failed"
  fi
  printf '%s\n' "$bin"
}

# All .sh files in the repo (excluding .git, pipelines/.tools, state).
sh_files()
{
  find "$REPO_ROOT" \
    \( -path "$REPO_ROOT/.git" -o -path "$REPO_ROOT/pipelines/.tools" -o -path "$REPO_ROOT/state/backups" \) -prune \
    -o -type f -name '*.sh' -print | sort
}

# All markdown files.
md_files()
{
  find "$REPO_ROOT" \
    \( -path "$REPO_ROOT/.git" -o -path "$REPO_ROOT/pipelines/.tools" -o -path "$REPO_ROOT/state/backups" \) -prune \
    -o -type f -name '*.md' -print | sort
}

# All yaml files (workflows + module manifests if any).
yml_files()
{
  find "$REPO_ROOT" \
    \( -path "$REPO_ROOT/.git" -o -path "$REPO_ROOT/pipelines/.tools" -o -path "$REPO_ROOT/state/backups" \) -prune \
    -o -type f \( -name '*.yml' -o -name '*.yaml' \) -print | sort
}
