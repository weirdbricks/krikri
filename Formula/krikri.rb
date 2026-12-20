class Krikri < Formula
  desc "Ansible-compatible automation tool, written in Crystal"
  homepage "https://github.com/weirdbricks/krikri"
  version "0.9.3997"
  license "GPL-3.0-or-later"

  on_macos do
    if Hardware::CPU.arm?
      url "https://github.com/weirdbricks/krikri/releases/download/v0.9.3997/krikri-v0.9.3997-darwin-arm64.tar.gz"
      sha256 "44bdec158b968ed4c8b2e2c9c85553212c289a10dea030ff225a1772a83b28ad"
    else
      url "https://github.com/weirdbricks/krikri/releases/download/v0.9.3997/krikri-v0.9.3997-darwin-x86_64.tar.gz"
      sha256 "2a866855d3f993e9fc00035b4e82514ef484ccc5c5318d639772b138cc191f12"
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
      url "https://github.com/weirdbricks/krikri/releases/download/v0.9.3997/krikri-v0.9.3997-linux-arm64.tar.gz"
      sha256 "d036651c2d3f3748d520b369c145671673dc0bc0cc04c89e971e7ff24a8c361f"
    else
      url "https://github.com/weirdbricks/krikri/releases/download/v0.9.3997/krikri-v0.9.3997-linux-x86_64.tar.gz"
      sha256 "a912cd2a4b733bba968af00a70126e8693c58feb4cbc7af7967790da9a95d8ff"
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
