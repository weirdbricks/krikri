class Krikri < Formula
  desc "Ansible-compatible automation tool, written in Crystal"
  homepage "https://github.com/weirdbricks/krikri"
  version "0.9.3316"
  license "GPL-3.0-or-later"

  on_macos do
    if Hardware::CPU.arm?
      url "https://github.com/weirdbricks/krikri/releases/download/v0.9.3316/krikri-v0.9.3316-darwin-arm64.tar.gz"
      sha256 "af52460fbe69f495dca248a1b04185974da2e31faf05d19159bea78f9cedd287"
    else
      url "https://github.com/weirdbricks/krikri/releases/download/v0.9.3316/krikri-v0.9.3316-darwin-x86_64.tar.gz"
      sha256 "26b5b23488c3457b9bbe2988e78e9a9eba574a8efbf8253d40c238a7d5125b63"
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
      url "https://github.com/weirdbricks/krikri/releases/download/v0.9.3316/krikri-v0.9.3316-linux-arm64.tar.gz"
      sha256 "6fae9df05ae89617f5abf17aa4c56bab4302648808778af0bd4ba1ed5a6576fb"
    else
      url "https://github.com/weirdbricks/krikri/releases/download/v0.9.3316/krikri-v0.9.3316-linux-x86_64.tar.gz"
      sha256 "b527a9c54b1b2ee14c86b4d9e6f4e730bfec142df90b25e6f680969ab6852967"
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
