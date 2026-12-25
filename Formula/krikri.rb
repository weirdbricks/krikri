class Krikri < Formula
  desc "Ansible-compatible automation tool, written in Crystal"
  homepage "https://github.com/weirdbricks/krikri"
  version "0.9.4025"
  license "GPL-3.0-or-later"

  on_macos do
    if Hardware::CPU.arm?
      url "https://github.com/weirdbricks/krikri/releases/download/v0.9.4025/krikri-v0.9.4025-darwin-arm64.tar.gz"
      sha256 "7ca0db83fd768b05c976a1d8bf22355b27d84c6300b031322b6dabdc399285da"
    else
      url "https://github.com/weirdbricks/krikri/releases/download/v0.9.4025/krikri-v0.9.4025-darwin-x86_64.tar.gz"
      sha256 "ebb7f8fef1dea1f70cb376ea18661b0c170d41959a3d22c93348299bfe741951"
    end

    # Unlike the Linux binaries (fully static musl builds, zero runtime
    # deps), the macOS binaries are dynamically linked against these at
    # their Homebrew-installed paths (confirmed via the release build's
    # own link command: -lgc/-lpcre2-8 resolve to
    # /opt/homebrew/opt/{bdw-gc,pcre2}, -lssl/-lcrypto to openssl@3) -
    # without them declared here, a fresh `brew install` never pulls
    # them in and krikri-playbook fails at dyld load time (confirmed
    # live: "Library not loaded: .../bdw-gc/lib/libgc.1.dylib").
    # gmp/libyaml are linked by the main binaries and xz's liblzma by
    # the plugin binaries; libz/libbz2/liblzma-the-lib/libiconv/
    # libutil are all system-provided on macOS, no formula needed
    # for those.
    depends_on "openssl@3"
    depends_on "pcre2"
    depends_on "bdw-gc"
    depends_on "gmp"
    depends_on "libyaml"
    depends_on "xz"
  end

  on_linux do
    if Hardware::CPU.arm?
      url "https://github.com/weirdbricks/krikri/releases/download/v0.9.4025/krikri-v0.9.4025-linux-arm64.tar.gz"
      sha256 "a653333555d18912199f41e8654130de1854ec52e24ea842d37cc5d2511e1a98"
    else
      url "https://github.com/weirdbricks/krikri/releases/download/v0.9.4025/krikri-v0.9.4025-linux-x86_64.tar.gz"
      sha256 "dc235fabda58d2e754a1b53712efc865aa972390746174bd3be84b505bd35e4c"
    end
  end

  # Each Ansible module is its own small binary, dispatched from
  # src/krikri/plugin_manager.cr#get_local_plugin_path by resolving a
  # "plugins" directory next to krikri-playbook's own (symlink-resolved)
  # executable path - so plugins/ must land in the same Cellar bin/ dir
  # as the four top-level binaries, not the usual libexec/share split.
  def install
    bin.install "krikri-playbook"
    bin.install "krikri"
    bin.install "krikri-lint"
    # krikri-vault is missing from the pinned release (v0.9.4025), and an
    # unconditional bin.install of a missing file fails the whole brew
    # install. Install it only where the tarball has it.
    bin.install "krikri-vault" if File.exist?("krikri-vault")
    bin.install "plugins"
  end

  test do
    assert_match "krikri #{version}", shell_output("#{bin}/krikri-playbook --version")
  end
end
