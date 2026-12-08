class Krikri < Formula
  desc "Ansible-compatible automation tool, written in Crystal"
  homepage "https://github.com/weirdbricks/krikri"
  version "0.9.3556"
  license "GPL-3.0-or-later"

  on_macos do
    if Hardware::CPU.arm?
      url "https://github.com/weirdbricks/krikri/releases/download/v0.9.3556/krikri-v0.9.3556-darwin-arm64.tar.gz"
      sha256 "a1a9e21e343dfa4c4337e2e271f118f97470df2ac75d56a8b54b02665cd9ec35"
    else
      url "https://github.com/weirdbricks/krikri/releases/download/v0.9.3556/krikri-v0.9.3556-darwin-x86_64.tar.gz"
      sha256 "17c72732cb1b04a4695ade6bd5e6bc5ef3cc4a89ef745e73bbbaa7b30f27dc7a"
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
      url "https://github.com/weirdbricks/krikri/releases/download/v0.9.3556/krikri-v0.9.3556-linux-arm64.tar.gz"
      sha256 "893ef4aca15c134df591d1994f5d3ceb1d38687a7ad3110838386efa66af6a06"
    else
      url "https://github.com/weirdbricks/krikri/releases/download/v0.9.3556/krikri-v0.9.3556-linux-x86_64.tar.gz"
      sha256 "4c197467bc23b2acd478e504c6db4a40b03108c759b4e098e79a56b92a922763"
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
