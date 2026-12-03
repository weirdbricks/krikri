class Krikri < Formula
  desc "Ansible-compatible automation tool, written in Crystal"
  homepage "https://github.com/weirdbricks/krikri"
  version "0.9.3413"
  license "GPL-3.0-or-later"

  on_macos do
    if Hardware::CPU.arm?
      url "https://github.com/weirdbricks/krikri/releases/download/v0.9.3413/krikri-v0.9.3413-darwin-arm64.tar.gz"
      sha256 "02d17f6bbf26ddc359d9401bbdb899f04718c327b462cbeb7eadbd588979aa4f"
    else
      url "https://github.com/weirdbricks/krikri/releases/download/v0.9.3413/krikri-v0.9.3413-darwin-x86_64.tar.gz"
      sha256 "ac1fda5d4d64c9599440f1375d6e0077d09656640328d040c39281488a70f4ba"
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
      url "https://github.com/weirdbricks/krikri/releases/download/v0.9.3413/krikri-v0.9.3413-linux-arm64.tar.gz"
      sha256 "5d3a7ecf0cb22854f9cd7cfab508766ef5cf9fb83b2d84d4cc255f524a7a2c28"
    else
      url "https://github.com/weirdbricks/krikri/releases/download/v0.9.3413/krikri-v0.9.3413-linux-x86_64.tar.gz"
      sha256 "e5806d05765bf8e04966bddf1fc69701524603c69d4fbf659733ee4582c9dabc"
    end
  end

  # Each Ansible module is its own small binary, dispatched from
  # src/krikri/plugin_manager.cr#get_local_plugin_path by resolving a
  # "plugins" directory next to krikri-playbook's own (symlink-resolved)
  # executable path - so plugins/ must land in the same Cellar bin/ dir
  # as the three top-level binaries, not the usual libexec/share split.
  def install
    bin.install "krikri-playbook"
    bin.install "krikri"
    bin.install "krikri-lint"
    bin.install "plugins"
  end

  test do
    assert_match "krikri #{version}", shell_output("#{bin}/krikri-playbook --version")
  end
end
