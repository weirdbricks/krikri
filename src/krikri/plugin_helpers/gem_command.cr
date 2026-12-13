require "../shell"

module Krikri
  module PluginHelpers
    # GemCommand - pure logic for building `gem install`/`gem uninstall`/
    # `gem list` command lines. No I/O here - the plugin itself runs the
    # resulting commands. Verified against real community.general gem.py's
    # install()/uninstall()/get_installed_versions() source directly (flag
    # order included), and against the argv a logging shim observed real
    # ansible-playbook feed `gem`.
    #
    # Every argv ELEMENT is rendered with Shell.quote_arg, which is
    # Python's shlex.quote character class: real's `cmd` is
    # `' '.join(shlex.quote(arg) for arg in args)` (basic.py's
    # _clean_args), so a plain `https://rubygems.org` or `^rake$` prints
    # bare while a path with a space comes back single-quoted. Rendering a
    # value with hand-written double quotes instead (`--source "url"`)
    # diverges byte for byte in a failing task's `cmd` (issue #2643).
    module GemCommand
      # *target* is the module's gem_source (which real gem.py defaults to
      # name): the install positional, never name itself. *include_doc*
      # defaults to FALSE in real's argument_spec, so the common case adds
      # --no-document and an explicit include_doc: true omits it.
      def self.install_command(
        executable : String, target : String, version : String?,
        user_install : Bool, bindir : String?, repository : String?,
        include_dependencies : Bool, norc : Bool,
        pre_release : Bool = false, include_doc : Bool = false,
        env_shebang : Bool = false, build_flags : String? = nil,
        force : Bool = false, install_dir : String? = nil,
      ) : String
        String.build do |io|
          io << executable << " install"
          install_flags(io, version, user_install, bindir, repository, include_dependencies,
            norc, pre_release, include_doc, env_shebang, install_dir)
          # gem_source and build_flags are each ONE argv element in real
          # (fmt.as_list / as_opt_val), so a path or flag string with a
          # space must not word-split.
          io << " " << Shell.quote_arg(target)
          io << " -- " << Shell.quote_arg(build_flags) if build_flags
          io << " --force" if force
        end
      end

      # Real install()'s args_order, up to the positional: subcmd, norc,
      # version, repository, dependency flag, user-install, install_dir,
      # bindir, pre_release, documentation flag, env_shebang.
      private def self.install_flags(io : IO, version : String?, user_install : Bool, bindir : String?,
                                     repository : String?, include_dependencies : Bool, norc : Bool,
                                     pre_release : Bool, include_doc : Bool, env_shebang : Bool,
                                     install_dir : String?) : Nil
        io << " --norc" if norc
        io << " --version " << Shell.quote_arg(version) if version
        io << " --source " << Shell.quote_arg(repository) if repository
        io << " --ignore-dependencies" unless include_dependencies
        io << (user_install ? " --user-install" : " --no-user-install")
        io << " --install-dir " << Shell.quote_arg(install_dir) if install_dir
        io << " --bindir " << Shell.quote_arg(bindir) if bindir
        io << " --pre" if pre_release
        io << " --no-document" unless include_doc
        io << " --env-shebang" if env_shebang
      end

      def self.uninstall_command(executable : String, name : String, version : String?, norc : Bool,
                                 force : Bool = false, install_dir : String? = nil, bindir : String? = nil) : String
        # Real uninstall's arg order: subcmd, norc, install_dir, bindir,
        # version (--version X, or --all when no version), --executable
        # (always emitted), force (only when the force param is set), name.
        # install_dir/bindir are the same flags install() takes, so a
        # module managing a private gem dir must remove from that dir too
        # (issue #2643 - a missing --install-dir left the gem in place and
        # the removed gem's own idempotency probe then reported the wrong
        # answer).
        String.build do |io|
          io << executable << " uninstall"
          io << " --norc" if norc
          io << " --install-dir " << Shell.quote_arg(install_dir) if install_dir
          io << " --bindir " << Shell.quote_arg(bindir) if bindir
          if version
            io << " --version " << Shell.quote_arg(version)
          else
            io << " --all"
          end
          io << " --executable"
          io << " --force" if force
          io << " " << Shell.quote_arg(name)
        end
      end

      # Real get_installed_versions' list command: `gem list [--norc]
      # [--remote [--source <repository>]] ^name$`. The `--source` only
      # rides along with `--remote`, and `^name$` is one argv element
      # (shlex-quoted in real's `cmd` display because of `^`/`$`).
      def self.list_command(executable : String, name : String, remote : Bool, repository : String?, norc : Bool) : String
        String.build do |io|
          io << executable << " list"
          io << " --norc" if norc
          if remote
            io << " --remote"
            io << " --source " << Shell.quote_arg(repository) if repository
          end
          io << " " << Shell.quote_arg("^#{name}$")
        end
      end

      # Real community.general gem.py's get_installed_versions parser for
      # `gem list` / `gem list --remote` output: each line matching
      # /\S+\s+\((?:default: )?(.+)\)/, versions split on ", ", and only
      # the first token of each kept (strips platform suffixes like
      # "x86_64-linux"). The module's idempotency check is an exact-string
      # membership test of the version param against this list.
      def self.parse_list_versions(output : String) : Array(String)
        versions = [] of String
        output.each_line do |line|
          if match = line.match(/\S+\s+\((?:default: )?(.+)\)/)
            match[1].split(", ").each do |v|
              versions << v.split[0]
            end
          end
        end
        versions
      end
    end
  end
end
