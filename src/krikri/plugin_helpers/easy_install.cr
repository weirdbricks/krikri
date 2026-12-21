require "json"

module Krikri
  module PluginHelpers
    # EasyInstall - pure logic for the easy_install plugin: the
    # easy_install command construction and the installed check the real
    # module uses (`--dry-run` output containing "Downloading" means the
    # package is NOT installed). Split out so this logic is unit-spec-able
    # (execution needs a real host with easy_install, which no spec
    # environment has).
    module EasyInstall
      STATE_CHOICES              = %w[present latest]
      DEFAULT_STATE              = "present"
      DEFAULT_VIRTUALENV_COMMAND = "virtualenv"
      DEFAULT_EXECUTABLE         = "easy_install"

      # `executable_arguments` in the Ansible module: --upgrade for latest,
      # nothing for present.
      def self.executable_arguments(state : String?) : Array(String)
        state == "latest" ? ["--upgrade"] : [] of String
      end

      # _get_easy_install's candidate_basenames: an absolute executable is
      # used verbatim (never searched for), any other explicit executable is
      # tried before the bare easy_install fallback.
      def self.candidate_basenames(executable : String) : Array(String)
        candidates = [DEFAULT_EXECUTABLE]
        candidates.unshift(executable) unless executable.starts_with?("/")
        candidates
      end

      # _get_easy_install's opt_dirs: `if env is None: [] else: [f"{env}/bin"]`.
      # The module uses this exact prefix for the easy_install lookup
      # (including the virtualenv == "" case, which is not None -> "/bin").
      def self.opt_dirs(virtualenv : String?) : Array(String)
        virtualenv.nil? ? [] of String : ["#{virtualenv}/bin"]
      end

      # run_command's argv for the installed probe: `install_package` builds
      # [easy_install] + executable_arguments + ["--dry-run"] + [name].
      def self.probe_argv(executable : String, arguments : Array(String), name : String) : Array(String)
        [executable] + arguments + ["--dry-run"] + [name]
      end

      # run_command's argv for the real install invocation.
      def self.install_argv(executable : String, arguments : Array(String), name : String) : Array(String)
        [executable] + arguments + [name]
      end

      # The shell-escaped form of one argv (Ansible passes argv directly;
      # plugins here run it through the target shell with each word quoted).
      def self.shell_command(argv : Array(String)) : String
        argv.map { |token| Process.quote(token) }.join(' ')
      end

      def self.probe_command(executable : String, arguments : Array(String), name : String) : String
        shell_command(probe_argv(executable, arguments, name))
      end

      def self.install_command(executable : String, arguments : Array(String), name : String) : String
        shell_command(install_argv(executable, arguments, name))
      end

      def self.venv_activate_path(virtualenv : String) : String
        "#{virtualenv}/bin/activate"
      end

      # The Ansible module builds `f"{virtualenv} {env}"` (+ the
      # --system-site-packages flag) as a STRING and hands it to
      # run_command, which shlex-splits it (no quoting of its own).
      def self.venv_create_command(virtualenv_bin : String, virtualenv : String, site_packages : Bool) : String
        cmd = "#{virtualenv_bin} #{virtualenv}"
        cmd += " --system-site-packages" if site_packages
        cmd
      end

      # The Ansible module's _is_package_installed: "Downloading" in the
      # --dry-run output means easy_install would fetch it, i.e. it is
      # not installed.
      def self.installed?(probe_output : String) : Bool
        !probe_output.includes?("Downloading")
      end

      # ansible-core's check_type_str: None becomes "", containers become
      # Python's str() (their repr), scalars their Python text.
      def self.check_type_str(value : JSON::Any?) : String
        return "" if value.nil?
        case raw = value.raw
        when Nil                   then ""
        when String                then raw
        when Bool                  then raw ? "True" : "False"
        when Int64, Int32, Float64 then raw.to_s
        when Array, Hash           then python_repr(value)
        else                            raw.to_s
        end
      end

      # Python's repr() for check_type_str's container conversion.
      def self.python_repr(value : JSON::Any) : String
        case raw = value.raw
        when Hash(String, JSON::Any)
          "{#{raw.map { |key, item| "#{python_repr_string(key)}: #{python_repr(item)}" }.join(", ")}}"
        when Array(JSON::Any)
          "[" + raw.map { |item| python_repr(item) }.join(", ") + "]"
        when Nil
          "None"
        when Bool
          raw ? "True" : "False"
        when Int64, Int32, Float64
          raw.to_s
        else
          python_repr_string(raw.as(String))
        end
      end

      def self.python_repr_string(raw : String) : String
        quote = raw.includes?('\'') && !raw.includes?('"') ? '"' : '\''
        escaped = String.build do |io|
          raw.each_char do |char|
            case char
            when '\\'  then io << "\\\\"
            when '\n'  then io << "\\n"
            when '\r'  then io << "\\r"
            when '\t'  then io << "\\t"
            when quote then io << '\\' << char
            else
              if char.ord < 0x20 || char.ord == 0x7f
                io << "\\x" << char.ord.to_s(16).rjust(2, '0')
              else
                io << char
              end
            end
          end
        end
        "#{quote}#{escaped}#{quote}"
      end
    end
  end
end
