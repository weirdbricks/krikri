require "./vault"

module Krikri
  # `encrypt_string`, as ansible-core 2.21.6 runs it: the stdin/prompt choice
  # of VaultCLI.post_process_args, execute_encrypt_string, the name matching
  # and stderr delimiters of _format_output_vault_strings, and
  # format_ciphertext_yaml (cli/vault.py). It reopens VaultCli so the helpers
  # it shares with the other subcommands stay private to that module.
  module VaultCli
    # format_ciphertext_yaml indents the vault text this far under the key.
    ENCRYPT_STRING_INDENT = " " * 10

    # The source names ansible uses in the stderr delimiter.
    FROM_PROMPT = "the interactive prompt"
    FROM_STDIN  = "stdin"
    FROM_ARGS   = "the command line args"

    # One string to encrypt: its text, where it came from and the variable
    # name it is written under (nil for a bare `!vault |` block).
    record EncryptStringItem, text : String, source : String, name : String?

    private def self.encrypt_string_run(opts : Options) : Nil
      stdin_name = opts.stdin_name.presence
      # ansible reads stdin when "-" is among the arguments, when --stdin-name
      # gives a non-empty name, or when there are no arguments and no prompt.
      read_stdin = opts.files.includes?("-") || !stdin_name.nil? || (opts.files.empty? && !opts.prompt?)

      # Checked before any password is asked for, as post_process_args does.
      if opts.prompt? && read_stdin
        fail_options("The --prompt option is not supported if also reading input from stdin")
      end

      secrets = load_secrets(opts, create_new_password: true)
      chosen = encrypt_secret(secrets, opts)

      items = [] of EncryptStringItem
      items << encrypt_string_prompt_item(opts) if opts.prompt?
      items << encrypt_string_stdin_item(stdin_name) if read_stdin
      items.concat(encrypt_string_arg_items(opts))

      encrypt_string_write(items, chosen, opts.output_file || "-")
    end

    # -p: a variable name (empty for none) and then the string itself. Only
    # the string is hidden, unless --show-input.
    private def self.encrypt_string_prompt_item(opts : Options) : EncryptStringItem
      name_line = visible_prompt("Variable name (enter for no name): ")
      name = name_line.empty? ? nil : name_line
      text = if opts.show_input?
               visible_prompt("String to encrypt:")
             else
               # The secret prompt goes to stderr: ansible's getpass writes
               # to the terminal, and stdout may be the output file.
               read_secret("String to encrypt (hidden): ", STDERR) || eof_error
             end
      fail_options("The plaintext provided from the prompt was empty, not encrypting") if text.empty?
      EncryptStringItem.new(text, FROM_PROMPT, name)
    end

    # All of stdin is the string, newline and all.
    private def self.encrypt_string_stdin_item(stdin_name : String?) : EncryptStringItem
      if STDOUT.tty?
        STDERR.puts "Reading plaintext input from stdin. (ctrl-d to end input, twice if your content does not already have a newline)"
      end
      data = STDIN.getb_to_end
      fail_options("stdin was empty, not encrypting") if data.empty?
      text = stdin_text(data)
      # display.display("\n") on stdout: ends the line the typed input left open.
      STDOUT.puts if STDOUT.tty? && !text.ends_with?('\n')
      EncryptStringItem.new(text, FROM_STDIN, stdin_name)
    end

    # The arguments, "-" left out. They pair up with --name options in order;
    # extra arguments get no name, and extra names are dropped without a word.
    private def self.encrypt_string_arg_items(opts : Options) : Array(EncryptStringItem)
      args = opts.files.reject { |arg| arg == "-" }
      names = opts.names
      paired = Math.min(names.size, args.size)
      if !names.empty? && args.size > paired
        STDERR.puts "The number of --name options do not match the number of args."
        STDERR.puts %(The last named variable will be "#{names.last}". The rest will not have names.)
      end

      args.map_with_index do |arg, index|
        fail_options("The plaintext provided from the command line args was empty, not encrypting") if arg.empty?
        EncryptStringItem.new(arg, FROM_ARGS, index < names.size ? names[index] : nil)
      end
    end

    # Encrypts every item, with the delimiters on stderr when there are
    # several, and writes the blocks to *target* ("-" is stdout).
    private def self.encrypt_string_write(items : Array(EncryptStringItem), chosen : VaultSecrets::Secret, target : String) : Nil
      show_delimiter = items.size > 1
      blocks = [] of String
      items.each_with_index do |item, index|
        ciphertext = Vault.encrypt(item.text, chosen.password, chosen.label)
        name = item.name.presence
        blocks << encrypt_string_block(ciphertext, name)
        next unless show_delimiter

        ordinal = index + 1
        if name
          STDERR.puts %(# The encrypted version of variable ("#{name}", the string ##{ordinal} from #{item.source}).)
        else
          STDERR.puts "# The encrypted version of the string ##{ordinal} from #{item.source}.)"
        end
      end

      # ansible joins the blocks with newlines and ends the output with one more.
      content = blocks.join("\n") + "\n"
      if STDOUT.tty? && target == "-"
        # ansible writes the blocks to a buffered stdout that is flushed only
        # at exit, so on a terminal its success line comes out first.
        STDERR.puts "Encryption successful"
        write_target(target, content)
      else
        write_target(target, content)
        STDERR.puts "Encryption successful" if STDOUT.tty?
      end
    end

    # format_ciphertext_yaml: "name: !vault |" (or "!vault |"), then the vault
    # text one line each, indented.
    private def self.encrypt_string_block(ciphertext : String, name : String?) : String
      header = name ? "#{name}: !vault |" : "!vault |"
      body = ciphertext.lines.map { |line| "#{ENCRYPT_STRING_INDENT}#{line}" }
      ([header] + body).join("\n")
    end

    # ansible's input(): the prompt goes to stdout with no newline after it,
    # and the typed line is read from stdin (echoed only by a terminal).
    private def self.visible_prompt(prompt : String) : String
      print prompt
      STDOUT.flush
      line = STDIN.gets(chomp: false)
      eof_error if line.nil?
      line.chomp('\n')
    end

    # Python's EOFError at a prompt is not handled by ansible: it ends the run
    # as an unexpected exception (exit 250), with the traceback that is not
    # reproduced here.
    private def self.eof_error : NoReturn
      fail_error("Unexpected Exception, this is probably a bug: EOF when reading a line", 250)
    end

    # The text of stdin. ansible reads it with Python's sys.stdin.read(), so
    # bytes that are not UTF-8 end the run with an unexpected exception.
    private def self.stdin_text(data : Bytes) : String
      text = String.new(data)
      return text if text.valid_encoding?

      fail_error("Unexpected Exception, this is probably a bug: 'utf-8' codec #{utf8_decode_error(data)}", 250)
    end

    # Python's UnicodeDecodeError text for the first bad byte sequence.
    private def self.utf8_decode_error(data : Bytes) : String
      index = 0
      while index < data.size
        lead = data[index]
        if lead < 0x80
          index += 1
          next
        end

        width, low, high = utf8_lead_rules(lead)
        return utf8_span_message(index, index + 1, "invalid start byte", data) if width == 0

        if message = utf8_continuation_error(data, index, width, low, high)
          return message
        end
        index += width
      end
      "decode error"
    end

    # How many bytes a UTF-8 sequence starting with *lead* has, and the range
    # its second byte must fall in (the third and fourth are 0x80..0xBF). A
    # width of 0 means *lead* cannot start a sequence.
    private def self.utf8_lead_rules(lead : UInt8) : {Int32, UInt8, UInt8}
      case lead
      when 0xC2..0xDF             then {2, 0x80_u8, 0xBF_u8}
      when 0xE0                   then {3, 0xA0_u8, 0xBF_u8}
      when 0xE1..0xEC, 0xEE..0xEF then {3, 0x80_u8, 0xBF_u8}
      when 0xED                   then {3, 0x80_u8, 0x9F_u8}
      when 0xF0                   then {4, 0x90_u8, 0xBF_u8}
      when 0xF1..0xF3             then {4, 0x80_u8, 0xBF_u8}
      when 0xF4                   then {4, 0x80_u8, 0x8F_u8}
      else                             {0, 0_u8, 0_u8}
      end
    end

    # The message for a sequence at *index* that is cut short or has a byte
    # outside its range, or nil when it is complete and well formed.
    private def self.utf8_continuation_error(data : Bytes, index : Int32, width : Int32, low : UInt8, high : UInt8) : String?
      offset = 1
      while offset < width
        position = index + offset
        return utf8_span_message(index, data.size, "unexpected end of data", data) if position >= data.size

        byte = data[position]
        range_low, range_high = offset == 1 ? {low, high} : {0x80_u8, 0xBF_u8}
        unless byte >= range_low && byte <= range_high
          return utf8_span_message(index, position, "invalid continuation byte", data)
        end
        offset += 1
      end
      nil
    end

    # Python's wording: a single byte is named alone, a longer span by its range.
    private def self.utf8_span_message(start : Int32, finish : Int32, reason : String, data : Bytes) : String
      if finish - start == 1
        "can't decode byte 0x#{data[start].to_s(16).rjust(2, '0')} in position #{start}: #{reason}"
      else
        "can't decode bytes in position #{start}-#{finish - 1}: #{reason}"
      end
    end
  end
end
