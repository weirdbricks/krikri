module Krikri
  # Where ansible-core's package WOULD be installed on this host, spelled
  # the way ansible's own tracebacks spell it. Those frames embed the install
  # path, and a counterfeited traceback has to name a path; krikri never
  # READS an installation to derive it (that would make its output depend on
  # what the controller has installed - see KNOWN_MISSING.md's "krikri never
  # consults an installed ansible-core or collections tree"). The path comes
  # from this interpreter's own sysconfig, the same answer `pip install
  # ansible-core` would have targeted, and the Python version that decides
  # whether the traceback carries PEP 657 caret lines (Python 3.13 suppresses
  # them for a frame whose failing instruction is a plain call statement,
  # while 3.11/3.12 print one under every frame - live-verified vs
  # ansible-core 2.21.6 on Python 3.12.16 and 3.13.5 for issue #1540's
  # `serial:` crash).
  module AnsibleInstall
    # The install path the first counterfeited tracebacks were captured
    # from (the kpg podman image's debian:trixie-slim). Only used when no
    # Python interpreter can be found - a controller with none has no other
    # answer to give.
    CAPTURED_PACKAGE = "/usr/local/lib/python3.13/dist-packages/ansible"

    @@package_path : String?
    @@python_minor : Int32?
    @@stdlib_path : String?
    @@site_info : Tuple(String?, String?)? = nil

    # The `ansible` package directory (`.../site-packages/ansible`).
    # A user-site install (pip install --user) shadows the system purelib
    # on the controller; when that site directory exists it is the path
    # the controller's ansible imports from, so prefer it. Computed from
    # the interpreter's own site/sysconfig data, never by inspecting an
    # installed ansible tree.
    def self.package_path : String
      @@package_path ||= begin
        user_site, _ = python_site_info
        if user_site && File.directory?(user_site)
          File.join(user_site, "ansible")
        else
          purelib_package_path || CAPTURED_PACKAGE
        end
      end
    end

    # The Python stdlib directory (`.../lib/python3.X`) that the
    # counterfeited tracebacks name for stdlib frames (copy.py).
    def self.stdlib_path : String
      @@stdlib_path ||= begin
        _, stdlib = python_site_info
        stdlib || "/usr/lib/python3.#{python_minor}"
      end
    end

    # Minor version of the Python that owns that directory, read off the
    # path (`.../python3.12/...` -> 12). An unversioned distro directory
    # (`/usr/lib/python3/dist-packages`) leaves the interpreter unknown, and
    # 3.13 is assumed: it is what current distros ship, and it prints the
    # fewer caret lines, so an unknown host never gets extra output it might
    # not have.
    def self.python_minor : Int32
      @@python_minor ||= begin
        if match = package_path.match(%r{/python3\.(\d+)/})
          match[1].to_i
        else
          13
        end
      end
    end

    def self.caret_lines? : Bool
      python_minor < 13
    end

    # Where a root `pip install ansible-core` would have put the package:
    # this interpreter's sysconfig purelib. Pure path computation - it
    # imports nothing from ansible and touches no installed package, so the
    # answer is the same on a controller that has ansible-core and one that
    # has never seen it.
    private def self.purelib_package_path : String?
      return nil unless purelib = python_purelib
      return nil unless purelib.includes?("/python3")
      File.join(purelib, "ansible")
    end

    private def self.python_purelib : String?
      output = IO::Memory.new
      status = Process.run("python3",
        ["-c", "import sysconfig; print(sysconfig.get_paths()['purelib'])"],
        output: output, error: Process::Redirect::Close)
      return nil unless status.success?
      purelib = output.to_s.strip
      purelib.empty? ? nil : purelib
    rescue
      nil
    end

    # (user site, stdlib) from the controller's own python3. HOME is
    # forced to the passwd home so a test or caller overriding HOME cannot
    # move the path (the existing "independent of the controller" rule).
    # A shim/python that does not answer both marked lines yields nil for
    # that piece, keeping the purelib fallback.
    private def self.python_site_info : Tuple(String?, String?)
      if cached = @@site_info
        return cached
      end
      output = IO::Memory.new
      script = "import os, pwd, site, sys, sysconfig; " \
               "home = pwd.getpwuid(os.getuid()).pw_dir; " \
               "site.USER_SITE = os.path.join(home, '.local', 'lib', " \
               "'python%d.%d' % sys.version_info[:2], 'site-packages'); " \
               "print('USER_SITE=' + site.getusersitepackages()); " \
               "print('STDLIB=' + sysconfig.get_paths()['stdlib'])"
      status = Process.run("python3", ["-c", script],
        output: output, error: Process::Redirect::Close)
      user_site : String? = nil
      stdlib : String? = nil
      if status.success?
        output.to_s.each_line do |line|
          if line.starts_with?("USER_SITE=")
            value = line.lchop("USER_SITE=").strip
            user_site = value unless value.empty?
          elsif line.starts_with?("STDLIB=")
            value = line.lchop("STDLIB=").strip
            stdlib = value unless value.empty?
          end
        end
      end
      @@site_info = {user_site, stdlib}
    rescue
      @@site_info = {nil, nil}
    end
  end
end
