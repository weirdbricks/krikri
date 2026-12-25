require "./vault"
require "./vault_editor"
require "./vault_secrets"
require "./version"
require "./vault_encrypt_string"

module Krikri
  # VaultCli - `krikri-playbook vault <subcommand> ...` and, run under the
  # name `krikri-vault` (a hardlink of bin/krikri-playbook, see
  # krikri-playbook.cr), `krikri-vault <subcommand> ...`. Both match real
  # `ansible-vault`'s CLI shape. `create`/`edit` (which launch the editor)
  # live in VaultEditor.
  module VaultCli
    STANDALONE_NAME = "krikri-vault"

    # The command the user typed, quoted in every usage line. Set by `run`.
    @@program = "krikri-playbook vault"

    # The subcommands, in the order ansible-vault lists them.
    SUBCOMMANDS = %w(create decrypt edit view encrypt encrypt_string rekey)

    # argparse's usage blocks, captured from ansible-core 2.21.6 on an
    # 80-column non-tty. "ansible-vault" stands for the program name; it is
    # substituted when printed so the error text names the command typed.
    TOP_USAGE = [
      "usage: ansible-vault [-h] [--version] [-v]",
      "                     {create,decrypt,edit,view,encrypt,encrypt_string,rekey} ...",
    ]

    SUBCOMMAND_USAGE = {
      "create" => [
        "usage: ansible-vault create [-h] [--encrypt-vault-id ENCRYPT_VAULT_ID]",
        "                            [--vault-id VAULT_IDS] [-J |",
        "                            --vault-password-file VAULT_PASSWORD_FILES] [-v]",
        "                            [--skip-tty-check]",
        "                            [file_name ...]",
      ],
      "edit" => [
        "usage: ansible-vault edit [-h] [--encrypt-vault-id ENCRYPT_VAULT_ID]",
        "                          [--vault-id VAULT_IDS] [-J |",
        "                          --vault-password-file VAULT_PASSWORD_FILES] [-v]",
        "                          [file_name ...]",
      ],
      "encrypt" => [
        "usage: ansible-vault encrypt [-h] [--vault-id VAULT_IDS] [-J |",
        "                             --vault-password-file VAULT_PASSWORD_FILES] [-v]",
        "                             [--output OUTPUT_FILE]",
        "                             [--encrypt-vault-id ENCRYPT_VAULT_ID]",
        "                             [file_name ...]",
      ],
      "decrypt" => [
        "usage: ansible-vault decrypt [-h] [--output OUTPUT_FILE]",
        "                             [--vault-id VAULT_IDS] [-J |",
        "                             --vault-password-file VAULT_PASSWORD_FILES] [-v]",
        "                             [file_name ...]",
      ],
      "view" => [
        "usage: ansible-vault view [-h] [--vault-id VAULT_IDS] [-J |",
        "                          --vault-password-file VAULT_PASSWORD_FILES] [-v]",
        "                          [file_name ...]",
      ],
      "encrypt_string" => [
        "usage: ansible-vault encrypt_string [-h] [--vault-id VAULT_IDS] [-J |",
        "                                    --vault-password-file VAULT_PASSWORD_FILES]",
        "                                    [-v] [--output OUTPUT_FILE]",
        "                                    [--encrypt-vault-id ENCRYPT_VAULT_ID] [-p]",
        "                                    [--show-input] [-n ENCRYPT_STRING_NAMES]",
        "                                    [--stdin-name ENCRYPT_STRING_STDIN_NAME]",
        "                                    [string_to_encrypt ...]",
      ],
      "rekey" => [
        "usage: ansible-vault rekey [-h] [--vault-id VAULT_IDS] [-J |",
        "                           --vault-password-file VAULT_PASSWORD_FILES] [-v]",
        "                           [--encrypt-vault-id ENCRYPT_VAULT_ID]",
        "                           [--new-vault-password-file NEW_VAULT_PASSWORD_FILE |",
        "                           --new-vault-id NEW_VAULT_ID]",
        "                           [file_name ...]",
      ],
    }

    # Option strings -> {what it sets, takes a value}. The vault options are
    # ansible's add_vault_options and add_verbosity_options; the rest belong
    # to single subcommands (SUBCOMMAND_KINDS says which).
    OPTIONS = {
      "-h"                        => {:help, false},
      "--help"                    => {:help, false},
      "-v"                        => {:verbose, false},
      "--verbose"                 => {:verbose, false},
      "-J"                        => {:ask, false},
      "--ask-vault-password"      => {:ask, false},
      "--ask-vault-pass"          => {:ask, false},
      "--vault-id"                => {:vault_id, true},
      "--vault-password-file"     => {:password_file, true},
      "--vault-pass-file"         => {:password_file, true},
      "--output"                  => {:output, true},
      "--encrypt-vault-id"        => {:encrypt_vault_id, true},
      "--new-vault-password-file" => {:new_password_file, true},
      "--new-vault-id"            => {:new_vault_id, true},
      "-n"                        => {:name, true},
      "--name"                    => {:name, true},
      "--skip-tty-check"          => {:skip_tty_check, false},
      "-p"                        => {:prompt, false},
      "--prompt"                  => {:prompt, false},
      "--show-input"              => {:show_input, false},
      "--stdin-name"              => {:stdin_name, true},
    }

    # The option names argparse prints in its errors (joined as ansible's
    # option_strings are).
    KIND_NAMES = {
      help:              "-h/--help",
      verbose:           "-v/--verbose",
      ask:               "-J/--ask-vault-password/--ask-vault-pass",
      vault_id:          "--vault-id",
      password_file:     "--vault-password-file/--vault-pass-file",
      output:            "--output",
      encrypt_vault_id:  "--encrypt-vault-id",
      new_password_file: "--new-vault-password-file",
      new_vault_id:      "--new-vault-id",
      skip_tty_check:    "--skip-tty-check",
      name:              "-n/--name",
      prompt:            "-p/--prompt",
      show_input:        "--show-input",
      stdin_name:        "--stdin-name",
    }

    COMMON_KINDS = [:help, :verbose, :ask, :vault_id, :password_file]

    SUBCOMMAND_KINDS = {
      "create"         => COMMON_KINDS + [:encrypt_vault_id, :skip_tty_check],
      "edit"           => COMMON_KINDS + [:encrypt_vault_id],
      "encrypt"        => COMMON_KINDS + [:output, :encrypt_vault_id],
      "decrypt"        => COMMON_KINDS + [:output],
      "view"           => COMMON_KINDS,
      "encrypt_string" => COMMON_KINDS + [:output, :encrypt_vault_id, :prompt, :show_input, :name, :stdin_name],
      "rekey"          => COMMON_KINDS + [:encrypt_vault_id, :new_password_file, :new_vault_id],
    }

    # argparse's mutually exclusive groups: at most one option of each group.
    EXCLUSIVE_GROUPS = [
      [:ask, :password_file],
      [:new_password_file, :new_vault_id],
    ]

    # Everything one subcommand was given: ansible's CLIARGS for the vault
    # parser. Every subcommand fills the fields it accepts and leaves the rest.
    class Options
      property vault_ids = [] of String
      property vault_password_files = [] of String
      property? ask_vault_pass = false
      property encrypt_vault_id : String? = nil
      property output_file : String? = nil
      property new_vault_password_file : String? = nil
      property new_vault_id : String? = nil
      property? skip_tty_check = false
      property names = [] of String
      property? prompt = false
      property? show_input = false
      property stdin_name : String? = nil
      property files = [] of String
    end

    # A file or stdin that ansible would fail on with its AnsibleError
    # text; the file-handling commands turn it into fail_file.
    class Failure < Exception
    end

    def self.run(args : Array(String), program : String = "krikri-playbook vault") : Nil
      @@program = program
      subcommand = args[0]?
      unless subcommand
        argparse_error(nil, "the following arguments are required: action")
      end

      # --version exists only for the standalone name: `krikri-playbook vault`
      # keeps exactly the surface it had before krikri-vault existed.
      if subcommand == "--version" && program == STANDALONE_NAME
        print_version
        return
      end

      dispatch(subcommand, args[1..])
    rescue ex : Vault::Error
      fail_error(ex.message || "Vault error")
    rescue ex : File::NotFoundError
      fail_error(ex.message || "File not found")
    end

    private def self.dispatch(subcommand : String, rest : Array(String)) : Nil
      case subcommand
      when "create"         then create_command(rest)
      when "edit"           then edit_command(rest)
      when "encrypt"        then encrypt_command(rest)
      when "decrypt"        then decrypt_command(rest)
      when "view"           then view_command(rest)
      when "encrypt_string" then encrypt_string_command(rest)
      when "rekey"          then rekey_command(rest)
      when "-h", "--help"
        usage
      else
        argparse_error(nil, "argument action: invalid choice: '#{subcommand}' (choose from #{SUBCOMMANDS.join(", ")})")
      end
    end

    # Same shape as krikri-lint's --version: colour only on a terminal, or when
    # ANSIBLE_FORCE_COLOR=1 asks for it.
    private def self.print_version : Nil
      Colorize.enabled = true if ENV["ANSIBLE_FORCE_COLOR"]? == "1"
      puts Krikri.version_info(STANDALONE_NAME, Krikri::VERSION,
        "Ansible Vault encryption and decryption (ansible-vault counterpart)",
        color: Colorize.enabled?)
    end

    private def self.usage : Nil
      puts "Usage: #{@@program} {create|decrypt|edit|view|encrypt|encrypt_string|rekey} [options] [file ...]"
      puts ""
      puts "Examples:"
      puts "  #{@@program} create --vault-password-file pass.txt secrets.yml"
      puts "  #{@@program} edit --vault-password-file pass.txt secrets.yml"
      puts "  #{@@program} encrypt --vault-password-file pass.txt secrets.yml"
      puts "  #{@@program} decrypt --vault-password-file pass.txt secrets.yml"
      puts "  #{@@program} view --vault-password-file pass.txt secrets.yml"
      puts "  #{@@program} encrypt_string --vault-password-file pass.txt --name db_password 'hunter2'"
      puts "  #{@@program} rekey --vault-password-file old.txt --new-vault-password-file new.txt secrets.yml"
    end

    # argparse's error(): the usage of the parser that failed, then
    # "PROG: error: MESSAGE", exit 2. For a subcommand the usage is the
    # subcommand's; for the top level it is the program's. ansible also dumps
    # its full help after the error; that part is not reproduced.
    private def self.argparse_error(sub : String?, message : String) : NoReturn
      STDOUT.flush
      # Read the program name into a local first: reading @@program inside a
      # block trips a Crystal codegen bug (ClassVar#var cannot be nil).
      prog = @@program
      lines = sub ? SUBCOMMAND_USAGE[sub] : TOP_USAGE
      # argparse indents the continuation lines under the program name, so
      # they move by however much the name is longer or shorter than ansible's.
      shift = prog.size - "ansible-vault".size
      lines.each_with_index do |line, index|
        if index == 0 || !line.starts_with?(' ')
          STDERR.puts line.sub("ansible-vault", prog)
        elsif shift >= 0
          STDERR.puts((" " * shift) + line)
        else
          STDERR.puts line[-shift..]
        end
      end
      STDERR.puts(sub ? "#{prog} #{sub}: error: #{message}" : "#{prog}: error: #{message}")
      exit 2
    end

    # ansible's display.error for a failure not tied to one file: one
    # "[ERROR]:" line on stderr and the exit code ansible gives that error
    # (1 for an AnsibleError, 5 for AnsibleOptionsError).
    private def self.fail_error(message : String, code : Int32 = 1) : NoReturn
      STDOUT.flush
      STDERR.puts error_text("[ERROR]: #{message}")
      exit code
    end

    # ansible paints every error line red on a terminal, each line on its
    # own escape pair; off a terminal the text stays plain.
    private def self.error_text(line : String) : String
      STDERR.tty? ? "\e[0;31m#{line}\e[0m" : line
    end

    private def self.fail_options(message : String) : NoReturn
      fail_error(message, 5)
    end

    # ansible's error for one file: the summary, then the cause and the
    # origin it points at. ansible stops at the first file that fails, so
    # this exits 1 at once.
    private def self.fail_file(op : String, name : String, cause : String, origin : String, excerpt : String? = nil) : NoReturn
      STDOUT.flush
      lines = [
        "[ERROR]: Failed to #{op} '#{name}': #{cause}",
        "",
        "Failed to #{op} '#{name}'.",
        "",
        "<<< caused by >>>",
        "",
        cause,
        "Origin: #{origin}",
      ]
      # For stdin ansible also shows the data it failed on, under the origin.
      if excerpt
        lines << "" << excerpt
      end
      lines << ""
      lines.each { |line| STDERR.puts error_text(line) }
      exit 1
    end

    # Parses one subcommand's arguments as argparse does for ansible-vault:
    # options may sit among the file names, "--" ends the options, "-" is a
    # file name (stdin), and -v repeats or combines (-vvv). A bad value or a
    # conflicting pair is an argparse error (exit 2). Unknown options are
    # reported together after the scan, as argparse does.
    def self.parse_args(sub : String, args : Array(String)) : Options
      opts = Options.new
      kinds = SUBCOMMAND_KINDS[sub]
      given = [] of Symbol
      unknown = [] of String
      options_done = false
      index = 0

      while index < args.size
        arg = args[index]
        index += 1

        # A negative number is a value, not an option: argparse does that
        # because no vault option looks like one, so "-5" is a string to encrypt.
        if options_done || arg == "-" || !arg.starts_with?("-") || arg.matches?(/\A-(\d+|\d*\.\d+)\z/)
          opts.files << arg
          next
        end
        if arg == "--"
          options_done = true
          next
        end
        # -v has no value to store: every subcommand accepts it.
        next if arg.matches?(/\A-v+\z/)

        name, equals, inline = split_option(arg)
        spec = option_spec(name, equals, kinds)
        unless spec
          unknown << arg
          next
        end
        kind, takes_value = spec

        if kind == :help
          usage
          exit 0
        end

        text, index = option_value(sub, kind, takes_value, equals, inline, args, index)
        check_exclusive(sub, kind, given)
        given << kind
        assign_option(opts, kind, text)
      end

      argparse_error(nil, "unrecognized arguments: #{unknown.join(" ")}") unless unknown.empty?
      opts
    end

    # Splits an option argument into {name, equals, value} the way
    # argparse reads it. A short option that takes a value also takes it
    # attached: -nNAME and -n=NAME both give NAME, so the value is returned
    # with an "=" marker in the equals slot, as "--name=NAME" would be.
    private def self.split_option(arg : String) : {String, String, String}
      if arg.size > 2 && arg[0] == '-' && arg[1] != '-'
        spec = OPTIONS[arg[0, 2]]?
        if spec && spec[1]
          value = arg[2..]
          value = value[1..] if value.starts_with?('=')
          return {arg[0, 2], "=", value}
        end
      end
      arg.partition('=')
    end

    # The {kind, takes a value} of an option the subcommand accepts, or nil.
    # "--flag=value" is an error for a flag, so it counts as unknown.
    private def self.option_spec(name : String, equals : String, kinds : Array(Symbol)) : {Symbol, Bool}?
      spec = OPTIONS[name]?
      return nil if spec.nil? || !kinds.includes?(spec[0])
      return nil if !equals.empty? && !spec[1]
      spec
    end

    # The value of an option, taken from "=value" or the next argument; a
    # value that looks like an option is an argparse error. Returns the value
    # ("" for a flag) and the index of the next argument to read.
    private def self.option_value(sub : String, kind : Symbol, takes_value : Bool, equals : String,
                                  inline : String, args : Array(String), index : Int32) : {String, Int32}
      return {"", index} unless takes_value
      return {inline, index} unless equals.empty?
      if index < args.size && (args[index] == "-" || !args[index].starts_with?("-") || args[index].matches?(/\A-(\d+|\d*\.\d+)\z/))
        return {args[index], index + 1}
      end
      argparse_error(sub, "argument #{KIND_NAMES[kind]}: expected one argument")
    end

    # argparse's mutually exclusive groups: an option conflicts with a
    # different option of its group that came earlier.
    private def self.check_exclusive(sub : String, kind : Symbol, given : Array(Symbol)) : Nil
      EXCLUSIVE_GROUPS.each do |group|
        next unless group.includes?(kind)
        rival = given.find { |seen| group.includes?(seen) && seen != kind }
        argparse_error(sub, "argument #{KIND_NAMES[kind]}: not allowed with argument #{KIND_NAMES[rival]}") if rival
      end
    end

    private def self.assign_option(opts : Options, kind : Symbol, text : String) : Nil # ameba:disable Metrics/CyclomaticComplexity
      case kind
      when :vault_id          then opts.vault_ids << text
      when :password_file     then opts.vault_password_files << text
      when :ask               then opts.ask_vault_pass = true
      when :output            then opts.output_file = text == "-" ? text : VaultSecrets.unfrack(text)
      when :encrypt_vault_id  then opts.encrypt_vault_id = text
      when :new_password_file then opts.new_vault_password_file = text
      when :new_vault_id      then opts.new_vault_id = text
      when :skip_tty_check    then opts.skip_tty_check = true
      when :name              then opts.names << text
      when :prompt            then opts.prompt = true
      when :show_input        then opts.show_input = true
      when :stdin_name        then opts.stdin_name = text
      end
    end

    # The checks ansible's VaultCLI.post_process_args makes on the parsed
    # options, before any password is asked for.
    private def self.post_process(opts : Options) : Nil
      opts.vault_ids.each do |id|
        if id.includes?(';')
          fail_options("'#{id}' is not a valid vault id. The character ';' is not allowed in vault ids")
        end
      end
      if opts.output_file && opts.files.size > 1
        fail_options("At most one input file may be used with the --output option")
      end
    end

    # Atomic (write-to-random-temp-then-rename), 0600. Renaming replaces
    # the target itself rather than following a symlink planted at it -
    # File.write would truncate whatever the symlink points at, letting
    # another local user redirect a decrypt's plaintext output to a path
    # of their choosing. Every file-writing subcommand goes through this.
    # *keep* gives the new file the mode and owner of the one it replaces,
    # which is what ansible's rekey preserves; the temp file is removed on
    # failure so no plaintext is left behind.
    private def self.atomic_write(path : String, content : String, keep : File::Info? = nil) : Nil
      tmp = File.join(File.dirname(path), ".#{File.basename(path)}.#{Random::Secure.hex(6)}.tmp")
      begin
        File.open(tmp, "w") do |io|
          io.chmod(0o600)
          io.write(content.to_slice)
        end
        if keep
          File.chmod(tmp, keep.permissions)
          File.chown(tmp, keep.owner_id.to_i, keep.group_id.to_i) rescue nil
        end
        File.rename(tmp, path)
      rescue ex
        File.delete(tmp) if File.exists?(tmp)
        raise ex
      end
    end

    # ansible loads every vault secret before anything else runs, and
    # treats a secret it cannot load as fatal right there: a [WARNING]
    # naming the source, then the same text as [ERROR], exit 1.
    # `ansible-playbook` and `ansible-vault` both get the pair from the
    # same setup_vault_secrets step, so both krikri CLIs print it here.
    # *warned*: the warning already went out (a skipped secret), so only
    # the [ERROR] is printed. *trailer* is what ansible prints after it.
    def self.fail_secret(message : String, warning : String, trailer : String = "", warned : Bool = false) : NoReturn
      STDERR.puts "[WARNING]: #{warning}" unless warned
      STDERR.puts "[ERROR]: #{message}"
      STDERR.print(trailer, "\n") unless trailer.empty?
      exit 1
    end

    # Reads one prompt line WITHOUT interpreting it: nil means stdin hit
    # EOF before a line (Python's getpass raises EOFError there), ""
    # means an empty line. What an empty secret means is the caller's
    # business - fatal for a vault password, "no password" for -k/-K.
    # *io* is where the prompt and the echo's newline go on a terminal:
    # getpass writes them to the terminal, not stdout, so a caller whose
    # stdout is a redirected output file passes STDERR.
    def self.read_secret(prompt : String, io : IO = STDOUT) : String?
      # getpass cannot control the terminal when stdin is a pipe or a
      # file - the CI shape (`echo "$PW" | ... --ask-vault-pass`): it
      # warns, then reads the echoed line from stdin, with the prompt on
      # stderr. Running stty against that non-tty would only print
      # "stty: ... isn't a terminal" on stderr; the piped password is
      # read either way, so skipping stty is what makes that invocation
      # quiet and identical to ansible's.
      unless STDIN.tty?
        STDERR.puts "Warning: Password input may be echoed."
        STDERR.print prompt
        STDERR.flush
        line = STDIN.gets
        # getpass writes its newline only after a line arrived; on EOF
        # the EOFError propagates first, leaving the prompt unterminated.
        STDERR.puts if line
        return line.try(&.chomp)
      end

      io.print prompt
      io.flush

      echo_disabled = begin
        Process.run("stty", ["-echo"], input: Process::Redirect::Inherit, output: Process::Redirect::Inherit, error: Process::Redirect::Inherit).success?
      rescue
        false
      end

      # Fail closed only where the risk is real: when stdin is a TTY but
      # echo couldn't be disabled (no stty), the typed password would be
      # echoed into shell history/CI logs - refuse.
      unless echo_disabled
        io.puts
        STDERR.puts "ERROR! Can't disable terminal echo; refusing to read the vault password insecurely (use --vault-password-file on a non-TTY stdin)"
        exit 1
      end

      begin
        password = STDIN.gets.try(&.chomp)
      ensure
        begin
          Process.run("stty", ["echo"], input: Process::Redirect::Inherit, output: Process::Redirect::Inherit, error: Process::Redirect::Inherit)
        rescue
        end
      end
      io.puts

      password
    end

    # Public: a prompt with no secret checks applied - ansible's -k/-K,
    # where an empty or EOF read simply means no password was supplied.
    def self.prompt_password(prompt : String = "Vault password: ") : String
      read_secret(prompt) || ""
    end

    # Public: the -K/--ask-become-pass prompt. ansible-core's cli/__init__.py
    # keys "[defaults to SSH password]" on ask_pass - the suffix appears only
    # when -k is also prompting for the connection password; a
    # --connection-password-file does not add it (verified against 2.21.6).
    def self.become_prompt(ask_pass : Bool) : String
      ask_pass ? "BECOME password[defaults to SSH password]: " : "BECOME password: "
    end

    # Public: a vault password prompt, applying the check ansible applies
    # to a secret as it loads it - an empty (or absent) password is fatal
    # up front instead of a later decryption failure rendered as
    # "Unknown error.". `vault_id` labels the prompt and the warning the
    # way ansible does for --vault-id LABEL@prompt.
    def self.prompt_vault_password(prompt : String = "Vault password: ", vault_id : String = "default") : String
      password = read_secret(prompt)

      if password.nil?
        message = "EOFError (ctrl-d) on prompt for (#{vault_id})"
        fail_secret(message, "Error in vault password prompt (#{vault_id}): #{message}")
      end

      # ansible checks the line for emptiness before it strips it, so a
      # line of spaces is loaded as an empty secret (VaultSecrets.prompt).
      if password.empty?
        message = "Invalid vault password was provided"
        fail_secret(message, "Error in vault password prompt (#{vault_id}): #{message}")
      end

      password.strip
    end

    # Public: reads a vault password file the way ansible's
    # FileVaultSecret does - a missing file or an empty password is a
    # fatal secret-loading error, not an empty secret handed to every
    # later decrypt. The loading itself is VaultSecrets.load_file_secret,
    # which setup_vault_secrets also uses (and which, unlike here, lets a
    # failed file be skipped when another secret loads).
    def self.read_password_file(path : String, vault_id : String = "default") : String
      VaultSecrets.load_file_secret(path, vault_id, [] of VaultSecrets::Secret)
    rescue ex : VaultSecrets::SecretError
      fail_secret(ex.message.to_s, ex.warning, ex.trailer)
    end

    # The encrypting and rekeying subcommands take their secrets through
    # VaultSecrets, as ansible's setup_vault_secrets does; the common options
    # were parsed above.
    private def self.load_secrets(opts : Options, create_new_password : Bool = false) : Array(VaultSecrets::Secret)
      ids = VaultSecrets.configured_identity_list + opts.vault_ids
      secrets = VaultSecrets.setup(ids, opts.vault_password_files, opts.ask_vault_pass?, create_new_password)
      fail_options("A vault password is required to use Ansible's Vault") if secrets.empty?
      secrets
    end

    # --encrypt-vault-id, else the configured ANSIBLE_VAULT_ENCRYPT_IDENTITY.
    # An empty option counts as not given, as in ansible's truthiness test.
    private def self.encrypt_id(opts : Options) : String?
      opts.encrypt_vault_id.presence || VaultSecrets.configured_encrypt_identity
    end

    # ansible's match_encrypt_secret and the --encrypt-vault-id checks around
    # it in run(). *ambiguous_ok*: rekey takes the first of several new
    # secrets where the encrypting subcommands refuse to choose.
    private def self.encrypt_secret(secrets : Array(VaultSecrets::Secret), opts : Options, ambiguous_ok : Bool = false) : VaultSecrets::Secret
      encrypt_id = encrypt_id(opts)

      if secrets.size > 1 && encrypt_id.nil? && !ambiguous_ok
        fail_options("The vault-ids #{secrets.map(&.label).join(",")} are available to encrypt. Specify the vault-id to encrypt with --encrypt-vault-id")
      end
      if encrypt_id
        return secrets.find { |secret| secret.label == encrypt_id } ||
          fail_error("Did not find a match for --encrypt-vault-id=#{encrypt_id} in the known vault-ids [#{secrets.map { |secret| "'#{secret.label}'" }.join(", ")}]")
      end
      secrets.first
    end

    # The files a subcommand works on: no file means stdin, as in ansible.
    private def self.files_or_stdin(opts : Options) : Array(String)
      opts.files.empty? ? ["-"] : opts.files
    end

    # ansible's VaultEditor._real_path: symlinks are followed, so an in-place
    # write replaces the target and leaves the link alone. "-" is stdin.
    private def self.real_path(path : String) : String
      return path if path == "-"
      File.exists?(path) ? File.realpath(path) : File.expand_path(path)
    end

    # Where ansible reports a file's origin: stdin has none, a file its
    # absolute path.
    private def self.origin_of(path : String) : String
      path == "-" ? "<stdin>" : File.expand_path(path)
    end

    # ansible quotes the data behind a stdin error as Python's repr, and
    # prints [...] instead once that repr runs past 120 characters.
    private def self.stdin_excerpt(path : String, content : String) : String?
      return nil unless path == "-"
      text = py_bytes_repr(content.to_slice)
      text.size > 120 ? "[...]" : text
    end

    # Python's repr() of a bytes value: b'...' with \\ \n \r \t and \xNN
    # escapes; the quote is " only when the data has ' and no ".
    private def self.py_bytes_repr(data : Bytes) : String
      quote = data.includes?('\''.ord.to_u8) && !data.includes?('"'.ord.to_u8) ? '"' : '\''
      String.build do |io|
        io << 'b' << quote
        data.each do |byte|
          case byte.chr
          when '\\'  then io << "\\\\"
          when '\n'  then io << "\\n"
          when '\r'  then io << "\\r"
          when '\t'  then io << "\\t"
          when quote then io << '\\' << quote
          else
            if byte < 0x20 || byte >= 0x7f
              io << "\\x" << byte.to_s(16).rjust(2, '0')
            else
              io << byte.chr
            end
          end
        end
        io << quote
      end
    end

    # ansible's is_encrypted: the header starts the data and the data is ASCII.
    private def self.vault_header?(content : String) : Bool
      content.starts_with?(Vault::HEADER_PREFIX) && content.ascii_only?
    end

    # ansible's read_data: "-" is stdin, anything else a file read whole as
    # bytes. A file that cannot be read is a one-line error naming its path.
    private def self.read_source(path : String) : String
      return String.new(STDIN.getb_to_end) if path == "-"

      abs = File.expand_path(path)
      fail_error("Unable to read source file (#{abs}): [Errno 2] No such file or directory: '#{abs}'") unless File.exists?(abs)
      fail_error("Unable to read source file (#{abs}): [Errno 21] Is a directory: '#{abs}'") if File.directory?(abs)
      File.read(abs)
    rescue File::AccessDeniedError
      fail_error("Unable to read source file (#{abs}): [Errno 13] Permission denied: '#{abs}'")
    end

    # ansible's write_data: "-" is stdout, raw bytes; a file is replaced
    # atomically at mode 0600 (or *keep*'s mode and owner, for rekey).
    private def self.write_target(path : String, content : String, keep : File::Info? = nil) : Nil
      if path == "-"
        STDOUT.write(content.to_slice)
        STDOUT.flush
        return
      end

      dir = File.dirname(path)
      fail_error("Destination '#{dir}' not writable") unless File::Info.writable?(dir)
      atomic_write(path, content, keep)
    end

    # ansible prints a decrypted view with its display.display: the text,
    # plus a newline unless it already ends in one (Crystal's puts always adds
    # one). Display is text, so bytes that are not UTF-8 come out as "?" with
    # one warning; decrypt and the filter mode keep the raw bytes.
    private def self.print_text(text : String) : Nil
      unless text.valid_encoding?
        STDERR.puts %([WARNING]: Non UTF-8 encoded data replaced with "?" while displaying text to stdout/stderr.)
        text = text.scrub("?")
      end
      STDOUT.print(text)
      STDOUT.print('\n') unless text.ends_with?('\n')
    end

    # ansible's VaultLib.decrypt_and_get_vault_id. Every secret is tried in the
    # order it was given; the header's label narrows the list only when
    # DEFAULT_VAULT_ID_MATCH is on. A wrong password moves on to the next secret; a
    # malformed envelope stops at once, as ansible's AnsibleVaultFormatError does.
    private def self.decrypt_content(content : String, secrets : Array(VaultSecrets::Secret)) : String
      decrypt_with_secret(content, secrets)[0]
    end

    # The plaintext and the secret that opened it, which edit encrypts with.
    private def self.decrypt_with_secret(content : String, secrets : Array(VaultSecrets::Secret)) : {String, VaultSecrets::Secret}
      raise Failure.new("Input is not vault encrypted data.") unless vault_header?(content)

      cipher = content.lines.first.split(';')[2]?.try(&.strip)
      raise Failure.new("Vault envelope format error.") unless cipher
      raise Failure.new("Cipher '#{cipher}' could not be found.") unless cipher == "AES256"

      if AnsibleConfig.vault_id_match?
        label = Vault.header_vault_id(content)
        secrets = secrets.select { |secret| secret.label == label }
      end

      secrets.each do |secret|
        begin
          return {Vault.decrypt(content, secret.password), secret}
        rescue Vault::WrongPasswordError
          next
        rescue ex : Vault::Error
          raise Failure.new(ex.message || "Vault error")
        end
      end
      raise Failure.new("Decryption failed (no vault secrets were found that could decrypt).")
    end

    private def self.create_command(args : Array(String)) : Nil
      opts = parse_args("create", args)
      post_process(opts)
      secrets = load_secrets(opts, create_new_password: true)
      chosen = encrypt_secret(secrets, opts)

      fail_options("#{@@program} create can take only one filename argument") unless opts.files.size == 1
      fail_options("not a tty, editor cannot be opened") unless STDOUT.tty? || opts.skip_tty_check?

      report_editor do
        VaultEditor.create(opts.files.first, chosen.password, chosen.label, editor_save)
      end
    end

    # --encrypt-vault-id is accepted and ignored, as in ansible: a file keeps
    # the vault id in its header and the password that opened it.
    private def self.edit_command(args : Array(String)) : Nil
      opts = parse_args("edit", args)
      post_process(opts)
      secrets = load_secrets(opts)

      opts.files.each do |file|
        target = real_path(file)
        content = read_source(target)
        plaintext, secret = begin
          decrypt_with_secret(content, secrets)
        rescue ex : Failure
          fail_file("edit", target, ex.message.to_s, origin_of(target), stdin_excerpt(target, content))
        end
        report_editor do
          VaultEditor.edit(target, plaintext, secret.password, Vault.header_vault_id(content), editor_save)
        end
      end
    end

    private def self.editor_save : VaultEditor::Save
      VaultEditor::Save.new { |path, content, keep| atomic_write(path, content, keep) }
    end

    # Reports a VaultEditor failure, which it raises only once the plaintext
    # is gone. Ctrl-C ends as ansible ends; other signals are passed on to
    # ourselves so the caller sees how we died.
    private def self.report_editor(&) : Nil
      yield
    rescue ex : VaultEditor::Error
      fail_error(ex.message.to_s, ex.code)
    rescue ex : VaultEditor::Interrupted
      fail_error("User interrupted execution", 99) if ex.signal == Signal::INT
      Process.signal(ex.signal, Process.pid)
      sleep 1.second
      exit 128 + ex.signal.value
    end

    private def self.encrypt_command(args : Array(String)) : Nil
      opts = parse_args("encrypt", args)
      post_process(opts)
      secrets = load_secrets(opts, create_new_password: true)
      chosen = encrypt_secret(secrets, opts)

      STDERR.puts "Reading plaintext input from stdin" if opts.files.empty? && STDIN.tty?

      files_or_stdin(opts).each do |file|
        source = real_path(file)
        plaintext = read_source(source)
        fail_error("input is already encrypted") if vault_header?(plaintext)
        write_target(opts.output_file || source, Vault.encrypt(plaintext, chosen.password, chosen.label))
      end

      STDERR.puts "Encryption successful" if STDOUT.tty?
    end

    private def self.decrypt_command(args : Array(String)) : Nil
      opts = parse_args("decrypt", args)
      post_process(opts)
      secrets = load_secrets(opts)

      STDERR.puts "Reading ciphertext input from stdin" if opts.files.empty? && STDIN.tty?

      files_or_stdin(opts).each do |file|
        source = real_path(file)
        content = read_source(source)
        plaintext = begin
          decrypt_content(content, secrets)
        rescue ex : Failure
          fail_file("decrypt", source, ex.message.to_s, origin_of(source), stdin_excerpt(source, content))
        end
        write_target(opts.output_file || source, plaintext)
      end

      STDERR.puts "Decryption successful" if STDOUT.tty?
    end

    # view reads each file as the user named it (ansible does not resolve
    # symlinks here) and prints every plaintext in turn.
    private def self.view_command(args : Array(String)) : Nil
      opts = parse_args("view", args)
      post_process(opts)
      secrets = load_secrets(opts)

      opts.files.each do |file|
        content = read_source(file)
        plaintext = begin
          decrypt_content(content, secrets)
        rescue ex : Failure
          fail_file("view", file, ex.message.to_s, origin_of(file), stdin_excerpt(file, content))
        end
        print_text(plaintext)
      end
    end

    private def self.encrypt_string_command(args : Array(String)) : Nil
      opts = parse_args("encrypt_string", args)
      post_process(opts)
      encrypt_string_run(opts)
    end

    # rekey decrypts each file with the current secrets and writes it back
    # under the new one, keeping the file's mode and owner. ansible prints
    # "Rekey successful" once, after the loop, on stderr, whatever happened
    # to the files before.
    private def self.rekey_command(args : Array(String)) : Nil
      opts = parse_args("rekey", args)
      post_process(opts)
      old_secrets = load_secrets(opts)

      # ansible: with --encrypt-vault-id the new secrets start from the
      # configured identity list, without it they start empty; --new-vault-id
      # adds one either way.
      new_ids = encrypt_id(opts) ? VaultSecrets.configured_identity_list.dup : [] of String
      if new_vault_id = opts.new_vault_id
        new_ids << new_vault_id
      end
      new_files = [] of String
      if new_password_file = opts.new_vault_password_file
        new_files << new_password_file
      end

      new_secrets = VaultSecrets.setup(new_ids, new_files, opts.ask_vault_pass?, create_new_password: true)
      fail_options("A new vault password is required to use Ansible's Vault rekey") if new_secrets.empty?
      chosen = encrypt_secret(new_secrets, opts, ambiguous_ok: true)

      opts.files.each do |file|
        target = real_path(file)
        content = read_source(target)
        keep = File.info(target)
        plaintext = begin
          decrypt_content(content, old_secrets)
        rescue ex : Failure
          fail_file("rekey", target, ex.message.to_s, target)
        end
        atomic_write(target, Vault.encrypt(plaintext, chosen.password, chosen.label), keep)
      end

      STDERR.puts "Rekey successful"
    end
  end
end
