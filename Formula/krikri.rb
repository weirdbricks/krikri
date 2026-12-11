class Krikri < Formula
  desc "Ansible-compatible automation tool, written in Crystal"
  homepage "https://github.com/weirdbricks/krikri"
  version "0.9.3616"
  license "GPL-3.0-or-later"

  on_macos do
    if Hardware::CPU.arm?
      url "https://github.com/weirdbricks/krikri/releases/download/v0.9.3616/krikri-v0.9.3616-darwin-arm64.tar.gz"
      sha256 "d928723042a61a3e797fc9e1ba811759b4b8153ec9da950b2f0aed042090a3f2"
    else
      url "https://github.com/weirdbricks/krikri/releases/download/v0.9.3616/krikri-v0.9.3616-darwin-x86_64.tar.gz"
      sha256 "a83a0aef865592384ee25fb283d4e2b71dab566314b116e941b0dcdd493e174f"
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
      url "https://github.com/weirdbricks/krikri/releases/download/v0.9.3616/krikri-v0.9.3616-linux-arm64.tar.gz"
      sha256 "d4af2f78080cf9cd1738ac632c43325a1f4a7783a063af10af8ed03f6b3687c9"
    else
      url "https://github.com/weirdbricks/krikri/releases/download/v0.9.3616/krikri-v0.9.3616-linux-x86_64.tar.gz"
      sha256 "27481f009eeb21e1f5b30fd59f9a75052dde25b669c40db44b831175c02a1c2c"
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
