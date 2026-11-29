class Krikri < Formula
  desc "Ansible-compatible automation tool, written in Crystal"
  homepage "https://github.com/weirdbricks/krikri"
  version "0.9.3270"
  license "GPL-3.0-or-later"

  on_macos do
    if Hardware::CPU.arm?
      url "https://github.com/weirdbricks/krikri/releases/download/v0.9.3270/krikri-v0.9.3270-darwin-arm64.tar.gz"
      sha256 "abcde00ad2d2a7155467ce326e62af42222d82a6fb9ee3759301cffd62bef968"
    else
      url "https://github.com/weirdbricks/krikri/releases/download/v0.9.3270/krikri-v0.9.3270-darwin-x86_64.tar.gz"
      sha256 "1c048f0352411aba6e3f09bd9e66a880ee8f839f281fab7a483dbcc03fb838c0"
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
      url "https://github.com/weirdbricks/krikri/releases/download/v0.9.3270/krikri-v0.9.3270-linux-arm64.tar.gz"
      sha256 "a3ff79edf7399f813b185cd0a2788f33cf60bb85a2204157beeba691f22ded19"
    else
      url "https://github.com/weirdbricks/krikri/releases/download/v0.9.3270/krikri-v0.9.3270-linux-x86_64.tar.gz"
      sha256 "689a120684fd9978731df63d5780cb5b768ab1d4cfe2c98b39b2fbc12906bef9"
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
