require "option_parser"
require "./vault"
require "./vault_secrets"
require "./version"

module Krikri
  # VaultCli - `krikri-playbook vault <subcommand> ...` and, run under the
  # name `krikri-vault` (a hardlink of bin/krikri-playbook, see
  # krikri-playbook.cr), `krikri-vault <subcommand> ...`. Both match real
  # `ansible-vault`'s CLI shape for the common, non-interactive
  # subcommands. `create`/`edit` (which launch $EDITOR) aren't implemented.
  module VaultCli
    STANDALONE_NAME = "krikri-vault"

    # The command the user typed, quoted in every usage line. Set by `run`.
    @@program = "krikri-playbook vault"

    def self.run(args : Array(String), program : String = "krikri-playbook vault") : Nil
      @@program = program
      subcommand = args[0]?
      unless subcommand
        usage
        exit 1
      end

      # --version exists only for the standalone name: `krikri-playbook vault`
      # keeps exactly the surface it had before krikri-vault existed.
      if subcommand == "--version" && program == STANDALONE_NAME
        print_version
        return
      end

      rest = args[1..]

      case subcommand
      when "encrypt"        then encrypt_command(rest)
      when "decrypt"        then decrypt_command(rest)
      when "view"           then view_command(rest)
      when "encrypt_string" then encrypt_string_command(rest)
      when "rekey"          then rekey_command(rest)
      when "-h", "--help"
        usage
      else
        STDERR.puts "Unknown vault subcommand: #{subcommand}"
        usage
        exit 1
      end
    rescue ex : Vault::Error
      STDERR.puts "ERROR! #{ex.message}"
      exit 1
    rescue ex : File::NotFoundError
      STDERR.puts "ERROR! #{ex.message}"
      exit 1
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
      puts "Usage: #{@@program} {encrypt|decrypt|view|encrypt_string|rekey} [options] [file ...]"
      puts ""
      puts "Examples:"
      puts "  #{@@program} encrypt --vault-password-file pass.txt secrets.yml"
      puts "  #{@@program} decrypt --vault-password-file pass.txt secrets.yml"
      puts "  #{@@program} view --vault-password-file pass.txt secrets.yml"
      puts "  #{@@program} encrypt_string --vault-password-file pass.txt --name db_password 'hunter2'"
      puts "  #{@@program} rekey --vault-password-file old.txt --new-vault-password-file new.txt secrets.yml"
    end

    # Every subcommand parses its options here. `-h`/`--help` prints the usage
    # and exits 0, as ansible-vault does. An unknown option or a value-less
    # option is a one-line error with exit 2 (ansible-vault's argparse code):
    # OptionParser's own exception would end the process with a backtrace.
    private def self.parse_options(args : Array(String), & : OptionParser ->) : Nil
      OptionParser.parse(args) do |parser|
        yield parser
        parser.on("-h", "--help", "Show this help") do
          usage
          exit 0
        end
      end
    rescue ex : OptionParser::InvalidOption | OptionParser::MissingOption
      STDERR.puts "ERROR! #{ex.message}"
      exit 2
    end

    # Atomic (write-to-random-temp-then-rename), 0600. Renaming replaces
    # the target itself rather than following a symlink planted at it -
    # File.write would truncate whatever the symlink points at, letting
    # another local user redirect a decrypt's plaintext output to a path
    # of their choosing. Every file-writing subcommand goes through this.
    private def self.atomic_write(path : String, content : String) : Nil
      tmp = File.join(File.dirname(path), ".#{File.basename(path)}.#{Random::Secure.hex(6)}.tmp")
      File.open(tmp, "w") do |io|
        io.chmod(0o600)
        io.write(content.to_slice)
      end
      File.rename(tmp, path)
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
    def self.read_secret(prompt : String) : String?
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

      print prompt
      STDOUT.flush

      echo_disabled = begin
        Process.run("stty", ["-echo"], input: Process::Redirect::Inherit, output: Process::Redirect::Inherit, error: Process::Redirect::Inherit).success?
      rescue
        false
      end

      # Fail closed only where the risk is real: when stdin is a TTY but
      # echo couldn't be disabled (no stty), the typed password would be
      # echoed into shell history/CI logs - refuse.
      unless echo_disabled
        puts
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
      puts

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

    private def self.resolve_password(vault_password_file : String?) : String
      vault_password_file ? read_password_file(vault_password_file) : prompt_vault_password
    end

    private def self.encrypt_command(args : Array(String)) : Nil
      vault_password_file, output_path, files = parse_file_args(args)

      if files.empty?
        STDERR.puts "Usage: #{@@program} encrypt [--vault-password-file FILE] [--output FILE] FILE ..."
        exit 1
      end

      # --output with multiple input files would write EVERY file's
      # ciphertext to the ONE output path (last writer wins), leaving
      # all the earlier input files unencrypted in place while reporting
      # "Encryption successful" for each - exactly the silent multi-file
      # overwrite this guard prevents.
      if output_path && files.size > 1
        STDERR.puts "Error: --output can only be used with a single FILE (got #{files.size}); omit --output to encrypt files in place."
        exit 1
      end

      password = resolve_password(vault_password_file)

      files.each do |file|
        content = File.read(file)
        if Vault.encrypted?(content)
          puts "#{file} is already encrypted"
          next
        end

        atomic_write(output_path || file, Vault.encrypt(content, password))
        puts "Encryption successful"
      end
    end

    private def self.decrypt_command(args : Array(String)) : Nil
      vault_password_file, output_path, files = parse_file_args(args)

      if files.empty?
        STDERR.puts "Usage: #{@@program} decrypt [--vault-password-file FILE] [--output FILE] FILE ..."
        exit 1
      end

      if output_path && files.size > 1
        STDERR.puts "Error: --output can only be used with a single FILE (got #{files.size}); omit --output to decrypt files in place."
        exit 1
      end

      password = resolve_password(vault_password_file)

      files.each do |file|
        content = File.read(file)
        atomic_write(output_path || file, Vault.decrypt(content, password))
        puts "Decryption successful"
      end
    end

    private def self.view_command(args : Array(String)) : Nil
      vault_password_file, _output_path, files = parse_file_args(args)

      if files.size != 1
        STDERR.puts "Usage: #{@@program} view [--vault-password-file FILE] FILE"
        exit 1
      end

      password = resolve_password(vault_password_file)
      puts Vault.decrypt(File.read(files[0]), password)
    end

    private def self.encrypt_string_command(args : Array(String)) : Nil
      vault_password_file = nil
      name = nil
      strings = [] of String

      parse_options(args) do |parser|
        parser.on("--vault-password-file=FILE", "Vault password file") { |file| vault_password_file = file }
        parser.on("--name=NAME", "Variable name to use in the output") { |value| name = value }
        parser.unknown_args { |extra| strings.concat(extra) }
      end

      unless name
        STDERR.puts "Usage: #{@@program} encrypt_string [--vault-password-file FILE] --name VAR_NAME 'plaintext'"
        exit 1
      end

      if strings.empty?
        STDERR.puts "Usage: #{@@program} encrypt_string [--vault-password-file FILE] --name VAR_NAME 'plaintext'"
        exit 1
      end

      password = resolve_password(vault_password_file)
      encrypted = Vault.encrypt(strings.join(" "), password)

      puts "#{name}: !vault |"
      encrypted.each_line { |line| puts "          #{line}" unless line.empty? }
    end

    private def self.rekey_command(args : Array(String)) : Nil
      vault_password_file = nil
      new_vault_password_file = nil
      files = [] of String

      parse_options(args) do |parser|
        parser.on("--vault-password-file=FILE", "Current vault password file") { |file| vault_password_file = file }
        parser.on("--new-vault-password-file=FILE", "New vault password file") { |file| new_vault_password_file = file }
        parser.unknown_args { |extra| files.concat(extra) }
      end

      if files.empty?
        STDERR.puts "Usage: #{@@program} rekey [--vault-password-file FILE] --new-vault-password-file FILE FILE ..."
        exit 1
      end

      old_password = resolve_password(vault_password_file)
      new_password = if file = new_vault_password_file
                       read_password_file(file)
                     else
                       prompt_password("New vault password: ")
                     end

      files.each do |target_file|
        plaintext = Vault.decrypt(File.read(target_file), old_password)
        # Atomic (write-to-temp-then-rename): an interrupt mid-write used
        # to leave the vault file truncated/destroyed - same pattern
        # async_jobs.cr's write_status uses (atomic_write).
        atomic_write(target_file, Vault.encrypt(plaintext, new_password))
        puts "Rekey successful"
      end
    end

    # Shared --vault-password-file/--output/positional-files parsing for
    # encrypt/decrypt/view.
    private def self.parse_file_args(args : Array(String)) : {String?, String?, Array(String)}
      vault_password_file = nil
      output_path = nil
      files = [] of String

      parse_options(args) do |parser|
        parser.on("--vault-password-file=FILE", "Vault password file") { |file| vault_password_file = file }
        parser.on("--output=FILE", "Output file (default: in place)") { |file| output_path = file }
        parser.unknown_args { |extra| files.concat(extra) }
      end

      {vault_password_file, output_path, files}
    end
  end
end
