class Krikri < Formula
  desc "Ansible-compatible automation tool, written in Crystal"
  homepage "https://github.com/weirdbricks/krikri"
  version "0.9.3500"
  license "GPL-3.0-or-later"

  on_macos do
    if Hardware::CPU.arm?
      url "https://github.com/weirdbricks/krikri/releases/download/v0.9.3500/krikri-v0.9.3500-darwin-arm64.tar.gz"
      sha256 "82e0852874a629faeb94caa3172fb98766d7ab65666f3b51ad3e36ab0df96a41"
    else
      url "https://github.com/weirdbricks/krikri/releases/download/v0.9.3500/krikri-v0.9.3500-darwin-x86_64.tar.gz"
      sha256 "4b9ad553f809976bca003ebefe78b088454bf07a943b2548e4e6151dee2278af"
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
      url "https://github.com/weirdbricks/krikri/releases/download/v0.9.3500/krikri-v0.9.3500-linux-arm64.tar.gz"
      sha256 "47b6c5179bd3a130307db4ba809231959d138894558754972a27c65fd6145502"
    else
      url "https://github.com/weirdbricks/krikri/releases/download/v0.9.3500/krikri-v0.9.3500-linux-x86_64.tar.gz"
      sha256 "eb915e216bb6d03804268ba606476af47d1c91b6768c742c6e24ae6cd7a1c0f1"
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
