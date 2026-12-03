class Krikri < Formula
  desc "Ansible-compatible automation tool, written in Crystal"
  homepage "https://github.com/weirdbricks/krikri"
  version "0.9.3429"
  license "GPL-3.0-or-later"

  on_macos do
    if Hardware::CPU.arm?
      url "https://github.com/weirdbricks/krikri/releases/download/v0.9.3429/krikri-v0.9.3429-darwin-arm64.tar.gz"
      sha256 "a0c055b064b38dd129beaf3920eedf0091d8e89260ee5ff68b787d10d4bb5496"
    else
      url "https://github.com/weirdbricks/krikri/releases/download/v0.9.3429/krikri-v0.9.3429-darwin-x86_64.tar.gz"
      sha256 "0e2091c624808648e587e850220de999a40c5e4e9df0a1e26b728a189f1789ef"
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
      url "https://github.com/weirdbricks/krikri/releases/download/v0.9.3429/krikri-v0.9.3429-linux-arm64.tar.gz"
      sha256 "0a44c9f49a054c610c44adc906b7fd9ae576805d6d52c4790207905616df6906"
    else
      url "https://github.com/weirdbricks/krikri/releases/download/v0.9.3429/krikri-v0.9.3429-linux-x86_64.tar.gz"
      sha256 "92af985924eb38439c800d8347e9a6f97cc5402b1fdd52e7f0b776b81c45981b"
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
