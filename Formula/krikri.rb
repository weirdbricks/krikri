class Krikri < Formula
  desc "Ansible-compatible automation tool, written in Crystal"
  homepage "https://github.com/weirdbricks/krikri"
  version "0.9.3234"
  license "GPL-3.0-or-later"

  on_macos do
    if Hardware::CPU.arm?
      url "https://github.com/weirdbricks/krikri/releases/download/v0.9.3234/krikri-v0.9.3234-darwin-arm64.tar.gz"
      sha256 "9906928670ec4c9efd05d57abe7eb0a1ad2c7065a77917f80fd7831d04808acc"
    else
      url "https://github.com/weirdbricks/krikri/releases/download/v0.9.3234/krikri-v0.9.3234-darwin-x86_64.tar.gz"
      sha256 "2a36b2a7b22615ae27744a2b81ff985db74d0d152a7dc835d87cacd034ddd7a9"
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
      url "https://github.com/weirdbricks/krikri/releases/download/v0.9.3234/krikri-v0.9.3234-linux-arm64.tar.gz"
      sha256 "86a6ff788fe04803d996973acf0227a685087af9a1a28ab794b8cee8e0932939"
    else
      url "https://github.com/weirdbricks/krikri/releases/download/v0.9.3234/krikri-v0.9.3234-linux-x86_64.tar.gz"
      sha256 "a40680aca0cb6697f6d8a5c73f78630db6d1f462be9905b5ba7121f673d594e4"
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
