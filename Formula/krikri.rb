class Krikri < Formula
  desc "Ansible-compatible automation tool, written in Crystal"
  homepage "https://github.com/weirdbricks/krikri"
  version "0.9.3377"
  license "GPL-3.0-or-later"

  on_macos do
    if Hardware::CPU.arm?
      url "https://github.com/weirdbricks/krikri/releases/download/v0.9.3377/krikri-v0.9.3377-darwin-arm64.tar.gz"
      sha256 "5cb88c0e781b77aa02380c59d4dded73b3040e4c8214220f9ff1824b5b84d675"
    else
      url "https://github.com/weirdbricks/krikri/releases/download/v0.9.3377/krikri-v0.9.3377-darwin-x86_64.tar.gz"
      sha256 "8bc7f21513c2778210213f9c91784f5d28aa3891ff87ff1c0b853f7ee06b1cd8"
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
      url "https://github.com/weirdbricks/krikri/releases/download/v0.9.3377/krikri-v0.9.3377-linux-arm64.tar.gz"
      sha256 "3a50f7324903585b1ab9ad68319dc5173e95cc4d693af7e535a9d7760f159ce0"
    else
      url "https://github.com/weirdbricks/krikri/releases/download/v0.9.3377/krikri-v0.9.3377-linux-x86_64.tar.gz"
      sha256 "ec0257962efec65f93dd8bd6bbb3e95ce6d0563884bc213d456bbe2f474d2fd3"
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
