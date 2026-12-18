class Krikri < Formula
  desc "Ansible-compatible automation tool, written in Crystal"
  homepage "https://github.com/weirdbricks/krikri"
  version "0.9.3957"
  license "GPL-3.0-or-later"

  on_macos do
    if Hardware::CPU.arm?
      url "https://github.com/weirdbricks/krikri/releases/download/v0.9.3957/krikri-v0.9.3957-darwin-arm64.tar.gz"
      sha256 "8f21e7953be73dd88464dccf3f1539e738075a577aea3835a8d851b277b1e7f1"
    else
      url "https://github.com/weirdbricks/krikri/releases/download/v0.9.3957/krikri-v0.9.3957-darwin-x86_64.tar.gz"
      sha256 "252e0d6d765a42e40269f6276016cac54bbc8c3871d31a905a198e48fc3a4973"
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
      url "https://github.com/weirdbricks/krikri/releases/download/v0.9.3957/krikri-v0.9.3957-linux-arm64.tar.gz"
      sha256 "4198fe03f4d35fabcc7083c61ba84e41f2e1286516dce981d9202433fae01128"
    else
      url "https://github.com/weirdbricks/krikri/releases/download/v0.9.3957/krikri-v0.9.3957-linux-x86_64.tar.gz"
      sha256 "1847e8fdb565641911b93fff03002fbc7aef9c83c7babe8f0ba9f2146fd97685"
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
