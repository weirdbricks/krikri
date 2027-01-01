class Krikri < Formula
  desc "Ansible-compatible automation tool, written in Crystal"
  homepage "https://github.com/weirdbricks/krikri"
  version "1.0.0"
  license "GPL-3.0-or-later"

  on_macos do
    if Hardware::CPU.arm?
      url "https://github.com/weirdbricks/krikri/releases/download/v1.0.0/krikri-v1.0.0-darwin-arm64.tar.gz"
      sha256 "aa75cfda2b7bdb8910fc8b0982ef6da25ef2a659e5650c29975904348e81e164"
    else
      url "https://github.com/weirdbricks/krikri/releases/download/v1.0.0/krikri-v1.0.0-darwin-x86_64.tar.gz"
      sha256 "428b5425653b11de9c1a6663bbda33b9d822725d70d29d91b1ded4fde9c6bb40"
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
      url "https://github.com/weirdbricks/krikri/releases/download/v1.0.0/krikri-v1.0.0-linux-arm64.tar.gz"
      sha256 "5630fd679c3344e6979157d81c8db9e5e963c2bf223f8f2525b55a728100a451"
    else
      url "https://github.com/weirdbricks/krikri/releases/download/v1.0.0/krikri-v1.0.0-linux-x86_64.tar.gz"
      sha256 "3da3b18f5bfd8ed6ee6a04c76ff757436ac6bf6e89438195418e06463e455e88"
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
    bin.install "krikri-vault"
    bin.install "plugins"
  end

  test do
    assert_match "krikri #{version}", shell_output("#{bin}/krikri-playbook --version")
  end
end
