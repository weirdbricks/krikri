class Krikri < Formula
  desc "Ansible-compatible automation tool, written in Crystal"
  homepage "https://github.com/weirdbricks/krikri"
  version "0.9.3557"
  license "GPL-3.0-or-later"

  on_macos do
    if Hardware::CPU.arm?
      url "https://github.com/weirdbricks/krikri/releases/download/v0.9.3557/krikri-v0.9.3557-darwin-arm64.tar.gz"
      sha256 "30c4738b0cdf30b6501d37021c8e3c69d59861712fbc64dccfb80157204486fe"
    else
      url "https://github.com/weirdbricks/krikri/releases/download/v0.9.3557/krikri-v0.9.3557-darwin-x86_64.tar.gz"
      sha256 "2c0e499ca9f8694661f5f9c07b021dffa250f74f89b8ca31a2dbb39011b39349"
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
      url "https://github.com/weirdbricks/krikri/releases/download/v0.9.3557/krikri-v0.9.3557-linux-arm64.tar.gz"
      sha256 "afb52dccea555854d8dcc1c078fb3083ff51f42cf192df544270d68f339170ae"
    else
      url "https://github.com/weirdbricks/krikri/releases/download/v0.9.3557/krikri-v0.9.3557-linux-x86_64.tar.gz"
      sha256 "98290475e222efb0d81e9cb805bcda241922bd0e3d3e824c61d0aec18f7cec49"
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
