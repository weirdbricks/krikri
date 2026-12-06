class Krikri < Formula
  desc "Ansible-compatible automation tool, written in Crystal"
  homepage "https://github.com/weirdbricks/krikri"
  version "0.9.3536"
  license "GPL-3.0-or-later"

  on_macos do
    if Hardware::CPU.arm?
      url "https://github.com/weirdbricks/krikri/releases/download/v0.9.3536/krikri-v0.9.3536-darwin-arm64.tar.gz"
      sha256 "08a8d211f3159f148b63bef3adfded8c8a29f3a4df566d82adac9db7c872cf51"
    else
      url "https://github.com/weirdbricks/krikri/releases/download/v0.9.3536/krikri-v0.9.3536-darwin-x86_64.tar.gz"
      sha256 "12c2621c808cb1076063279710d28452bf75399d1e986cc1cb392a558d18f11f"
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
      url "https://github.com/weirdbricks/krikri/releases/download/v0.9.3536/krikri-v0.9.3536-linux-arm64.tar.gz"
      sha256 "3be4db1a2419d3513e1e25da9e6cfd806a996cc3dbadd3a85fc9fe2965938a01"
    else
      url "https://github.com/weirdbricks/krikri/releases/download/v0.9.3536/krikri-v0.9.3536-linux-x86_64.tar.gz"
      sha256 "2d49ce536eb27b4df3ab458d5cef7453ef97bf4eec0c7de2628f5a0d70b2d20e"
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
