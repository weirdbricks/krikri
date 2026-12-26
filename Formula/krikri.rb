class Krikri < Formula
  desc "Ansible-compatible automation tool, written in Crystal"
  homepage "https://github.com/weirdbricks/krikri"
  version "0.9.4241"
  license "GPL-3.0-or-later"

  on_macos do
    if Hardware::CPU.arm?
      url "https://github.com/weirdbricks/krikri/releases/download/v0.9.4241/krikri-v0.9.4241-darwin-arm64.tar.gz"
      sha256 "340099b4dc386162b19174ea922e2226e2b617421a9dccbe7af529e52d56ce9e"
    else
      url "https://github.com/weirdbricks/krikri/releases/download/v0.9.4241/krikri-v0.9.4241-darwin-x86_64.tar.gz"
      sha256 "4b6d6e5b6d340f94e5371756a0f37e638dff4a4c815d8c3c484dfe6336aa2d6e"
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
      url "https://github.com/weirdbricks/krikri/releases/download/v0.9.4241/krikri-v0.9.4241-linux-arm64.tar.gz"
      sha256 "b9f39bd07ad3fbaf673366040d99b619e9b78eaacccc915bf83d3e940de67292"
    else
      url "https://github.com/weirdbricks/krikri/releases/download/v0.9.4241/krikri-v0.9.4241-linux-x86_64.tar.gz"
      sha256 "b1e79541c6d70f9ca49195de2e69dc85e5949f387a701e64cccd99df7137eb77"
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
