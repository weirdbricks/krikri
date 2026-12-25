require "./vault"
require "./vault_cli"
require "./ansible_config"
require "./onepassword_lookup"
require "./needle_lookup"
require "./variable_substitutor/filter_core"

module Krikri
  # VaultSecrets - the vault secrets of one command. The counterpart of
  # ansible-core's CLI.setup_vault_secrets (cli/__init__.py) together with
  # the secret classes of parsing/vault/__init__.py (FileVaultSecret,
  # ScriptVaultSecret, ClientScriptVaultSecret, PromptVaultSecret).
  #
  # Order, as ansible does it: the --vault-id slugs (the caller prepends the
  # configured ANSIBLE_VAULT_IDENTITY_LIST), then the --vault-password-file
  # values with the configured ANSIBLE_VAULT_PASSWORD_FILE last, then the
  # prompt when one is asked for. A secret that fails to load is a
  # [WARNING] and the others still load; the command fails only when NO
  # secret loaded, with the last failure as its [ERROR]. A failed prompt is
  # fatal at once.
  module VaultSecrets
    PROMPT_SOURCES = {"prompt", "prompt_ask_vault_pass"}

    # The option names argparse prints for the mutually exclusive
    # -J/--ask-vault-pass and --vault-password-file group.
    ASK_OPTION_NAME           = "-J/--ask-vault-password/--ask-vault-pass"
    PASSWORD_FILE_OPTION_NAME = "--vault-password-file/--vault-pass-file"

    # bytes.strip() with no argument, and the strip(b'\r\n') ansible applies
    # to a password read from a file or a script.
    ORIGIN_TRAILER = "Origin: <unknown>\n\n[...]\n"

    WHITESPACE = [0x20_u8, 0x09_u8, 0x0a_u8, 0x0d_u8, 0x0b_u8, 0x0c_u8]
    LINE_ENDS  = [0x0d_u8, 0x0a_u8]

    # One loaded secret. ansible keeps (vault_id, secret) pairs in a LIST,
    # not a map: two secrets may share a label and both are tried.
    record Secret, label : String, password : String

    # A secret that could not be loaded. `warning` is the text ansible prints
    # as [WARNING] when it skips the secret; the message is what it prints as
    # [ERROR] when nothing else loaded.
    class SecretError < Exception
      getter warning : String
      # Lines ansible prints after the [ERROR] message, for the errors it
      # raises with an origin attached (a vault error on a whole file).
      getter trailer : String

      def initialize(message : String, @warning : String, @trailer : String = "")
        super(message)
      end
    end

    # The identity label used where none is given (ANSIBLE_VAULT_IDENTITY).
    def self.configured_identity : String
      AnsibleConfig.vault_identity
    end

    # ANSIBLE_VAULT_PASSWORD_FILE / [defaults] vault_password_file.
    def self.configured_password_file : String?
      AnsibleConfig.vault_password_file
    end

    # ANSIBLE_VAULT_IDENTITY_LIST / [defaults] vault_identity_list. The
    # ansible-playbook and ad-hoc CLIs put these ahead of their --vault-id
    # values; setup itself does not.
    def self.configured_identity_list : Array(String)
      AnsibleConfig.vault_identity_list
    end

    # ANSIBLE_VAULT_ENCRYPT_IDENTITY / [defaults] vault_encrypt_identity,
    # the fallback for --encrypt-vault-id.
    def self.configured_encrypt_identity : String?
      AnsibleConfig.vault_encrypt_identity
    end

    # The secrets in ansible's order. *create_new_password* selects the
    # "New vault password"/"Confirm" prompts of the encrypting subcommands.
    # *auto_prompt* adds the prompt when no secret was named at all.
    def self.setup(vault_ids : Array(String), password_files : Array(String), ask_vault_pass : Bool,
                   create_new_password : Bool = false, auto_prompt : Bool = true) : Array(Secret)
      files = password_files.dup
      if configured = configured_password_file
        files << configured
      end
      identity = configured_identity

      slugs = vault_ids.dup
      files.each { |file| slugs << "#{identity}@#{file}" }
      slugs << "#{identity}@prompt_ask_vault_pass" if ask_vault_pass || (slugs.empty? && auto_prompt)

      secrets = [] of Secret
      last_error : SecretError? = nil

      slugs.each do |slug|
        name, source = split_vault_id(slug)

        if PROMPT_SOURCES.includes?(source)
          built_id = effective_label(name)
          password = prompt(prompt_formats(source, create_new_password), built_id, name)
          secrets << Secret.new(built_id, password)
          next
        end

        begin
          password = load_file_secret(source, name, secrets)
          secrets << Secret.new(effective_label(name), password)
        rescue error : SecretError
          STDERR.puts "[WARNING]: #{error.warning}"
          last_error = error
        end
      end

      if secrets.empty? && (error = last_error)
        VaultCli.fail_secret(error.message.to_s, error.warning, error.trailer, warned: true)
      end

      secrets
    end

    # Loads the secrets for one CLI run and registers them with Vault: the
    # shared front end of ansible-playbook and the ad-hoc command, which
    # both ansible runs with auto_prompt off. Callers expand the --vault-id
    # and --vault-password-file values with expand_vault_id and
    # expand_password_file BEFORE they change directory.
    def self.install(vault_id_args : Array(String), password_files : Array(String), ask_vault_pass : Bool) : Nil
      Vault.vault_id_match = AnsibleConfig.vault_id_match?
      # The configured list is read after krikri-playbook's chdir, so its
      # relative sources are expanded here against the invocation directory,
      # as ansible's file loader resolves them (it never changes directory).
      configured = configured_identity_list.map { |spec| expand_vault_id(spec) }
      secrets = setup(configured + vault_id_args, password_files, ask_vault_pass, auto_prompt: false)
      secrets.each { |secret| Vault.add_vault_id(secret.label, secret.password) }
    end

    # argparse's refusal of -J together with --vault-password-file. Named
    # after the option that came second, as argparse does. The usage block
    # argparse prints first is not reproduced.
    def self.option_conflict!(program : String, new_option : String, seen_option : String) : NoReturn
      STDERR.puts "#{program}: error: argument #{new_option}: not allowed with argument #{seen_option}"
      exit 2
    end

    # A --vault-id value's source is a file ansible resolves against the
    # invocation directory when it loads it. Expanding it up front keeps that
    # true after krikri-playbook changes directory. Prompt sources are kept.
    def self.expand_vault_id(spec : String) : String
      label, source = split_vault_id(spec)
      return spec if PROMPT_SOURCES.includes?(source)
      expanded = unfrack(source)
      label ? "#{label}@#{expanded}" : expanded
    end

    # ansible's unfrackpath(path, follow=False) for a vault password source,
    # against the invocation directory (AnsibleConfig.base_dir, which
    # krikri-playbook records before its chdir): environment variables
    # first, then a leading ~ or ~user, then the base directory for a
    # relative path, normalized. An undefined variable or unknown user stays
    # as written, as in Python.
    def self.unfrack(path : String) : String
      expanded = NeedleLookup.expand_user(VariableSubstitutor::FilterCore.expandvars(path))
      File.expand_path(expanded, AnsibleConfig.base_dir)
    end

    # --vault-password-file values are unfracked when the option is parsed
    # (unfrack_path(follow=False)), so they name an absolute path from then on.
    def self.expand_password_file(path : String) : String
      unfrack(path)
    end

    # The label a secret is registered under: an empty or absent label is the
    # configured identity (ansible: `vault_id_name or DEFAULT_VAULT_IDENTITY`).
    def self.effective_label(name : String?) : String
      name.nil? || name.empty? ? configured_identity : name
    end

    # {label or nil, source}: without an "@" the whole slug is the source,
    # as CLI.split_vault_id does.
    def self.split_vault_id(slug : String) : {String?, String}
      label, separator, source = slug.partition('@')
      separator.empty? ? {nil, slug} : {label, source}
    end

    # The prompt texts of PromptVaultSecret: the --vault-id prompt has the
    # labelled wording, --ask-vault-pass keeps the older Tower-compatible one.
    def self.prompt_formats(source : String, create_new_password : Bool) : Array(String)
      if source == "prompt"
        if create_new_password
          ["New vault password (%(vault_id)s): ", "Confirm new vault password (%(vault_id)s): "]
        else
          ["Vault password (%(vault_id)s): "]
        end
      elsif create_new_password
        ["New Vault password: ", "Confirm New Vault password: "]
      else
        ["Vault password: "]
      end
    end

    # PromptVaultSecret.load: every prompt in turn, each line must be
    # non-empty, stripped, and identical across the prompts. Any failure is
    # fatal at once, and the warning names the raw label (or "None" when the
    # --vault-id gave none), while the prompt text uses the built label.
    def self.prompt(formats : Array(String), built_id : String, warning_label : String?) : String
      passwords = formats.map do |format|
        line = VaultCli.read_secret(format.gsub("%(vault_id)s", built_id))
        fail_prompt(warning_label, "EOFError (ctrl-d) on prompt for (#{built_id})") if line.nil?
        fail_prompt(warning_label, "Invalid vault password was provided") if line.empty?
        line.strip
      end

      first = passwords.first
      passwords.each do |other|
        fail_prompt(warning_label, "Passwords do not match") unless other == first
      end
      first
    end

    private def self.fail_prompt(label : String?, message : String) : NoReturn
      VaultCli.fail_secret(message, "Error in vault password prompt (#{label_text(label)}): #{message}")
    end

    # FileVaultSecret / ScriptVaultSecret / ClientScriptVaultSecret: one
    # --vault-password-file or --vault-id source, loaded to its password.
    # *loaded* holds the secrets already loaded, which decrypt a password
    # file that is itself vault-encrypted. Failures raise SecretError with
    # ansible's wording and the file's absolute path.
    def self.load_file_secret(source : String, label : String?, loaded : Array(Secret)) : String
      this_path = unfrack(source)
      id = label_text(label)

      unless File.exists?(this_path)
        message = "The vault password file #{this_path} was not found"
        raise SecretError.new(message, "Error getting vault password file (#{id}): #{message}")
      end

      if File.directory?(this_path)
        message = "The vault password file provided '#{this_path}' can not be a directory"
        raise SecretError.new(message, "Error getting vault password file (#{id}): #{message}")
      end

      return run_script(this_path, source, label) if File::Info.executable?(this_path)

      begin
        raw = File.read(this_path).to_slice
      rescue File::Error
        message = "Could not read vault password file '#{this_path}'."
        raise SecretError.new(message, "Error in vault password file loading (#{id}): #{message}")
      end

      content = String.new(strip_bytes(raw, WHITESPACE))
      content = decrypt_password_file(content, loaded, id) if content.starts_with?("$ANSIBLE_VAULT")

      secret = strip_bytes(content.to_slice, LINE_ENDS)
      if secret.empty?
        message = "Invalid vault password was provided from file (#{this_path})"
        raise SecretError.new(message, "Error in vault password file loading (#{id}): #{message}")
      end
      String.new(secret)
    end

    # A password file encrypted with a secret loaded before it. Ansible
    # tries the loader's secrets in order, honouring DEFAULT_VAULT_ID_MATCH
    # for a labelled header.
    private def self.decrypt_password_file(text : String, loaded : Array(Secret), id : String) : String
      # VaultLib.decrypt with no secrets ever set: ansible says a password
      # must be given, with the origin block of an error raised on a value.
      if loaded.empty?
        message = "A vault password must be specified to decrypt data."
        raise SecretError.new(message, "Error in vault password file loading (#{id}): #{message}", ORIGIN_TRAILER)
      end

      candidates = loaded
      if AnsibleConfig.vault_id_match?
        label = Vault.header_vault_id(text)
        candidates = label.empty? ? [] of Secret : loaded.select { |secret| secret.label == label }
      end

      candidates.each do |secret|
        begin
          return Vault.decrypt(text, secret.password)
        rescue Vault::Error
          next
        end
      end

      message = "Decryption failed (no vault secrets were found that could decrypt)."
      raise SecretError.new(message, "Error in vault password file loading (#{id}): #{message}")
    end

    # ScriptVaultSecret._read_file and ClientScriptVaultSecret: runs the
    # executable and takes its stdout as the password. A "-client" script
    # gets `--vault-id LABEL` and its stderr is captured for its errors; a
    # plain script's stderr goes straight to the terminal, as in ansible.
    private def self.run_script(path : String, source : String, label : String?) : String
      client = script_is_client?(source)
      process = start_script(path, client, label)
      stdout_text, stderr_text = drain_script(process, client)
      rc = exit_code_of(process.wait)

      if message = script_failure(path, client, label, rc, stderr_text)
        raise SecretError.new(message, "Error in vault password file loading (#{label_text(label)}): #{message}")
      end

      secret = strip_bytes(stdout_text.to_slice, LINE_ENDS)
      if secret.empty?
        message = "Invalid vault password was provided from script (#{path})"
        raise SecretError.new(message, "Error in vault password file loading (#{label_text(label)}): #{message}")
      end
      String.new(secret)
    end

    # The child: stdin inherited, stdout piped, and stderr piped only for a
    # client script. A failed exec is the OSError ansible words its own way.
    private def self.start_script(path : String, client : Bool, label : String?) : Process
      command = [path]
      command.concat(["--vault-id", label]) if client && label && !label.empty?

      Process.new(command[0], command[1..],
        input: Process::Redirect::Inherit,
        output: Process::Redirect::Pipe,
        error: client ? Process::Redirect::Pipe : Process::Redirect::Inherit)
    rescue ex : RuntimeError
      errno = ex.os_error
      detail = errno ? "[Errno #{errno.value}] #{errno.message || "Unknown error"}: '#{path}'" : ex.message.to_s
      what = client ? "client script" : "script"
      message = "Problem running vault password #{what} #{path} (#{detail}). If this is not a script, remove the executable bit from the file."
      raise SecretError.new(message, "Error in vault password file loading (#{label_text(label)}): #{message}")
    end

    # Drains both pipes to EOF before the caller waits. The stderr reader
    # runs in a fiber, so a script that fills its stderr pipe cannot block
    # stdout. Returns {stdout, stderr}; stderr is "" unless it was piped.
    private def self.drain_script(process : Process, client : Bool) : {String, String}
      stderr_chan = Channel(String).new(1)
      if client && (err_io = process.error?)
        spawn { stderr_chan.send(err_io.gets_to_end) }
      else
        stderr_chan.send("")
      end
      stdout_text = process.output.gets_to_end
      {stdout_text, stderr_chan.receive}
    end

    # Python's returncode: a child killed by a signal reports -signal.
    private def self.exit_code_of(status : Process::Status) : Int32
      if signal = status.exit_signal?
        -signal.value
      else
        status.exit_code
      end
    end

    # The message for a script that exited unsuccessfully, nil when it did
    # not. A client script's exit 2 means "no secret for this vault id".
    private def self.script_failure(path : String, client : Bool, label : String?, rc : Int32, stderr_text : String) : String?
      id = label_text(label)
      if client && rc == 2
        return "Vault password client script #{path} did not find a secret for vault-id=#{id}: #{Krikri::OnePasswordLookup.bytes_repr(stderr_text)}"
      end
      return nil if rc == 0
      if client
        "Vault password client script #{path} returned non-zero (#{rc}) when getting secret for vault-id=#{id}: #{Krikri::OnePasswordLookup.bytes_repr(stderr_text)}"
      else
        # ansible does not capture a plain script's stderr, so its message
        # names None there.
        "Vault password script #{path} returned non-zero (#{rc}): None"
      end
    end

    # ansible's script_is_client: the file's stem (its name without the
    # extension) ends in "-client".
    def self.script_is_client?(source : String) : Bool
      script_stem(File.basename(source)).ends_with?("-client")
    end

    # os.path.splitext on a bare name: the extension starts at the last dot,
    # unless that dot is the first character or only leading dots precede it.
    private def self.script_stem(name : String) : String
      dot = name.rindex('.')
      return name unless dot
      prefix = name[0...dot]
      prefix.each_char.any? { |char| char != '.' } ? prefix : name
    end

    # The label as the warnings print it: the raw label, "None" when none
    # was given.
    private def self.label_text(label : String?) : String
      label || "None"
    end

    # bytes.strip(chars): drops the listed bytes from both ends only.
    private def self.strip_bytes(bytes : Bytes, chars : Array(UInt8)) : Bytes
      first = 0
      last = bytes.size
      while first < last && chars.includes?(bytes[first])
        first += 1
      end
      while last > first && chars.includes?(bytes[last - 1])
        last -= 1
      end
      bytes[first, last - first]
    end
  end
end
