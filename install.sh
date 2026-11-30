#!/bin/sh
# Installs Keel.
#
#   curl -fsSL https://raw.githubusercontent.com/GRimAce11/Keel/main/install.sh | sh
#
# On macOS it uses Homebrew, and Keel reads iOS and Android projects. On Linux
# (and Windows through WSL) it downloads the release binary for this machine,
# checks its SHA-256 and installs it under ~/.local, without sudo; there Keel
# reads Android projects, since iOS projects need a Mac.
#
# Settings, all optional:
#   KEEL_VERSION   a release tag such as v1.9.0 (default: the latest release)
#   KEEL_HOME      where the files go (default: ~/.local/lib/keel)
#   KEEL_BIN_DIR   where the `keel` command goes (default: ~/.local/bin)
#   KEEL_ARCHIVE   install from this local .tar.gz instead of downloading

set -eu

repo="GRimAce11/Keel"
say() { printf '%s\n' "$*"; }
fail() { printf 'keel install: %s\n' "$*" >&2; exit 1; }

case "$(uname -s)" in
  Darwin)
    if command -v brew >/dev/null 2>&1; then
      say "macOS: installing with Homebrew. Keel reads iOS and Android projects here."
      brew install GRimAce11/tap/keel
      exit 0
    fi
    fail "on macOS Keel installs with Homebrew. Install it from https://brew.sh, then run: brew install GRimAce11/tap/keel"
    ;;
  Linux) ;;
  *) fail "no Keel build for $(uname -s). Keel runs on macOS and Linux; on Windows, use WSL." ;;
esac

case "$(uname -m)" in
  x86_64 | amd64) arch=x86_64 ;;
  aarch64 | arm64) arch=aarch64 ;;
  *) fail "no Linux build for $(uname -m). Builds exist for x86_64 and aarch64." ;;
esac

name="keel-linux-$arch"
home="${KEEL_HOME:-$HOME/.local/lib/keel}"
bin_dir="${KEEL_BIN_DIR:-$HOME/.local/bin}"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

if [ -n "${KEEL_ARCHIVE:-}" ]; then
  cp "$KEEL_ARCHIVE" "$work/$name.tar.gz"
  [ -f "$KEEL_ARCHIVE.sha256" ] && cp "$KEEL_ARCHIVE.sha256" "$work/$name.tar.gz.sha256"
else
  if [ -n "${KEEL_VERSION:-}" ]; then
    base="https://github.com/$repo/releases/download/$KEEL_VERSION"
  else
    base="https://github.com/$repo/releases/latest/download"
  fi
  if command -v curl >/dev/null 2>&1; then
    get() { curl -fsSL "$1" -o "$2"; }
  elif command -v wget >/dev/null 2>&1; then
    get() { wget -q "$1" -O "$2"; }
  else
    fail "needs curl or wget to download."
  fi
  say "Downloading $name from $base"
  get "$base/$name.tar.gz" "$work/$name.tar.gz" || fail "could not download $base/$name.tar.gz"
  get "$base/$name.tar.gz.sha256" "$work/$name.tar.gz.sha256" || fail "could not download the checksum"
fi

if [ -f "$work/$name.tar.gz.sha256" ]; then
  expected=$(cut -d ' ' -f 1 < "$work/$name.tar.gz.sha256")
  actual=$(sha256sum "$work/$name.tar.gz" | cut -d ' ' -f 1)
  [ "$expected" = "$actual" ] || fail "checksum mismatch: expected $expected, got $actual. Nothing was installed."
  say "Checksum verified."
fi

tar xzf "$work/$name.tar.gz" -C "$work"
rm -rf "$home"
mkdir -p "$home" "$bin_dir"
cp -R "$work/$name/." "$home/"

# A small script rather than a link: Keel finds its templates beside the real
# binary, so it is run from there.
cat > "$bin_dir/keel" <<EOF
#!/bin/sh
exec "$home/keel" "\$@"
EOF
chmod +x "$bin_dir/keel" "$home/keel"

if ! "$bin_dir/keel" --version >/dev/null 2>&1; then
  fail "installed, but $home/keel does not run here. It needs glibc 2.35 or newer (Ubuntu 22.04+, Debian 12+)."
fi

say "Installed keel $("$bin_dir/keel" --version) to $bin_dir/keel"
case ":$PATH:" in
  *":$bin_dir:"*) ;;
  *) say "Add $bin_dir to your PATH, for example: echo 'export PATH=\"$bin_dir:\$PATH\"' >> ~/.bashrc" ;;
esac
say "This build reads Android projects; iOS projects are read on macOS."
say "Try it: cd your-app/android && keel context"
