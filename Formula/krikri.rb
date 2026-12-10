class Krikri < Formula
  desc "Ansible-compatible automation tool, written in Crystal"
  homepage "https://github.com/weirdbricks/krikri"
  version "0.9.3598"
  license "GPL-3.0-or-later"

  on_macos do
    if Hardware::CPU.arm?
      url "https://github.com/weirdbricks/krikri/releases/download/v0.9.3598/krikri-v0.9.3598-darwin-arm64.tar.gz"
      sha256 "f7f36dc34670f802056be863dca1324d54f4d4dbb38a2aaa6d5b476761c1c5bf"
    else
      url "https://github.com/weirdbricks/krikri/releases/download/v0.9.3598/krikri-v0.9.3598-darwin-x86_64.tar.gz"
      sha256 "383cfd2a6844b5a43ff92080d073d056eadda50ee308c21195d051ddf1334c3f"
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
      url "https://github.com/weirdbricks/krikri/releases/download/v0.9.3598/krikri-v0.9.3598-linux-arm64.tar.gz"
      sha256 "216712e0765900c4a340be6c0c7ae0920d9ab82014a2926fe65ffd7e28178650"
    else
      url "https://github.com/weirdbricks/krikri/releases/download/v0.9.3598/krikri-v0.9.3598-linux-x86_64.tar.gz"
      sha256 "485c1ec71b2d9639cdadbeaa20289a43fae8c682e34a72be12e33b237acd738a"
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
