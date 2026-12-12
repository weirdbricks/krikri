module Krikri
  module PluginHelpers
    # AuthorizedKeysFile - pure logic for ensuring a public key line is
    # present/absent in an OpenSSH authorized_keys-style file, entirely
    # without I/O so it's unit-testable with plain strings.
    module AuthorizedKeysFile
      # The Ansible module's own VALID_SSH2_KEY_TYPES (ansible.posix
      # authorized_key's parsekey): a line is a key line iff one of its
      # whitespace-separated tokens is exactly one of these.
      KEY_TYPES = %w(
        sk-ecdsa-sha2-nistp256@openssh.com
        sk-ecdsa-sha2-nistp256-cert-v01@openssh.com
        webauthn-sk-ecdsa-sha2-nistp256@openssh.com
        ecdsa-sha2-nistp256
        ecdsa-sha2-nistp256-cert-v01@openssh.com
        ecdsa-sha2-nistp384
        ecdsa-sha2-nistp384-cert-v01@openssh.com
        ecdsa-sha2-nistp521
        ecdsa-sha2-nistp521-cert-v01@openssh.com
        sk-ssh-ed25519@openssh.com
        sk-ssh-ed25519-cert-v01@openssh.com
        ssh-ed25519
        ssh-ed25519-cert-v01@openssh.com
        ssh-dss
        ssh-rsa
        ssh-xmss@openssh.com
        ssh-xmss-cert-v01@openssh.com
        rsa-sha2-256
        rsa-sha2-512
        ssh-rsa-cert-v01@openssh.com
        rsa-sha2-256-cert-v01@openssh.com
        rsa-sha2-512-cert-v01@openssh.com
        ssh-dss-cert-v01@openssh.com
      )

      # The real module keeps ssh options as an ordered keydict that allows
      # repeated names (`no-pty,no-pty` serializes as both entries), so this
      # is a list of pairs, not a Hash - a Hash would silently drop the
      # duplicate and change the rewritten line.
      private record ParsedKey,
        options : Array(Tuple(String, String?)),
        key_type : String,
        blob : String,
        comment : String

      private record SkippedLine, raw : String

      # parsekeys values carry the line's original index: serialize() sorts
      # on it, which is what keeps existing lines in file order while new
      # keys land after them.
      private record RankedEntry, entry : ParsedKey | SkippedLine, rank : Int32

      # Extracts the "type base64blob" portion of a key line, ignoring any
      # leading options and trailing comment - that's what makes a key
      # unique, matching how sshd itself treats authorized_keys entries.
      # Returns nil for blank/comment/unparseable lines.
      def self.key_signature(line : String) : String?
        parsed = parse_key(line)
        parsed ? "#{parsed.key_type} #{parsed.blob}" : nil
      end

      # Ensures `key_line`'s signature is present (or absent) in `text`.
      # Returns {new_text, changed}.
      def self.ensure(text : String, key_line : String, present : Bool) : {String, Bool}
        ensure_keys(text, [key_line], present)
      end

      # Multi-key form mirroring the Ansible module's enforce_state: each new
      # key is matched against the file by its blob (the Ansible module's
      # parsekeys dict is keyed on the blob alone), and "already present"
      # means the whole parsed key matches - blob, type, OPTIONS DICT, and
      # comment. key_options are part of that comparison in the real
      # module (its parsed_new_key[:4] != existing_keys[blob][:4] check),
      # so adding key_options: to an existing bare key is a real change:
      # the old line is deleted and the options-prefixed line re-serialized
      # (moved to the end of the file, like the Ansible module's
      # delete-then-reinsert). On any write the whole file is
      # re-serialized from its parsed keys, exactly like the Ansible module's
      # serialize() pass. With `exclusive` (state present only), every
      # existing key whose blob isn't among the new keys is deleted - the
      # Ansible module's "remove all other keys to honor exclusive".
      def self.ensure_keys(text : String, key_lines : Array(String), present : Bool, exclusive : Bool = false) : {String, Bool}
        # parsekeys is a dict keyed by blob, so a repeated blob collapses to
        # its LAST occurrence (the first survives only as the dict's insertion
        # position). Comments, blank and unparseable lines are dict entries
        # keyed by their raw bytes, which is why exclusive drops them and a
        # write preserves their exact bytes - including a missing final
        # newline, onto which serialize() then concatenates the next line.
        entries = parsekeys(text)

        changed = false
        keys_to_exist = [] of String
        max_rank = entries.size

        key_lines.compact_map { |line| parse_key(line) }.each_with_index do |new_key, index|
          existing = entries[new_key.blob]?.try(&.entry).as?(ParsedKey)
          matched = false
          if existing
            # A blob match with any field different is re-inserted only for
            # state=present; for state=absent the blob alone is enough.
            if !keys_match?(existing, new_key) && present
              entries.delete(new_key.blob)
              changed = true
            else
              matched = true
            end
          end

          if present
            keys_to_exist << new_key.blob
            unless matched
              entries[new_key.blob] = RankedEntry.new(new_key, max_rank + index)
              changed = true
            end
          elsif existing
            entries.delete(new_key.blob)
            changed = true
          end
        end

        # exclusive removes EVERY entry (parsed keys, comments, blank and
        # invalid lines alike) whose dict key isn't a requested blob.
        if present && exclusive
          entries.keys.reject { |key| keys_to_exist.includes?(key) }.each do |key|
            entries.delete(key)
            changed = true
          end
        end

        return {text, false} unless changed

        {serialize(entries), true}
      end

      # Ansible module's match: everything but the parse rank - blob (already
      # equal by lookup), type, option dict (order-insensitive, but repeated
      # names count), comment.
      private def self.keys_match?(existing : ParsedKey, new_key : ParsedKey) : Bool
        existing.key_type == new_key.key_type &&
          grouped_options(existing.options) == grouped_options(new_key.options) &&
          existing.comment == new_key.comment
      end

      # Python dict equality compares a key's list of values, so the same
      # option names in a different order still compare equal while a
      # duplicated name does not compare equal to a single one.
      private def self.grouped_options(options : Array(Tuple(String, String?))) : Hash(String, Array(String?))
        grouped = {} of String => Array(String?)
        options.each { |(name, value)| (grouped[name] ||= [] of String?) << value }
        grouped
      end

      private def self.parsekeys(text : String) : Hash(String, RankedEntry)
        entries = {} of String => RankedEntry
        # String#each_line(chomp: false) keeps each line's own terminator, so
        # a skipped line can be re-emitted byte-for-byte. (Ansible's
        # splitlines(True) does the same.)
        text.each_line(chomp: false).each_with_index do |line, rank|
          if parsed = parse_key(line)
            entries[parsed.blob] = RankedEntry.new(parsed, rank)
          else
            # parsekey replaces YAML's \# escape before its '#' comment test;
            # the raw-line fallback in parsekeys does not, so apply it only
            # for the comment-line shape that goes through parsekey's return.
            replaced = line.gsub("\\#", "#")
            raw = replaced.strip.split.first? == "#" ? replaced : line
            entries[raw] = RankedEntry.new(SkippedLine.new(raw), rank)
          end
        end
        entries
      end

      private def self.serialize(entries : Hash(String, RankedEntry)) : String
        # sorted() in the real module is stable over the dict's insertion
        # order, so ties keep their original order here too.
        ordered = entries.values.map_with_index { |entry, index| {entry, index} }
          .sort_by! { |(entry, index)| {entry.rank, index} }

        String.build do |io|
          ordered.each do |(entry, _index)|
            case value = entry.entry
            when ParsedKey
              option_str = ""
              unless value.options.empty?
                option_str = value.options.map do |(name, option_value)|
                  option_value ? "#{name}=#{option_value}" : name
                end.join(",") + " "
              end
              # The comment-less line really does end with a trailing space in
              # the Ansible module's output ("...%s %s %s\n" with an empty
              # comment) - reproduced here byte-for-byte.
              io << option_str << value.key_type << ' ' << value.blob << ' ' << value.comment << '\n'
            when SkippedLine
              # Skipped lines are the module's own raw input line, newline
              # included (or absent) - never re-rendered.
              io << value.raw
            end
          end
        end
      end

      # Mirrors the Ansible module's parsekey: whitespace-split tokens (its
      # shlex runs with quotes disabled, so a quoted option chunk with
      # spaces just becomes several tokens later re-joined), the first
      # known key-type token ends the options prefix, the blob follows it,
      # and everything after the blob is the comment.
      private def self.parse_key(line : String) : ParsedKey?
        # Ansible unescapes YAML's \# before tokenizing.
        stripped = line.gsub("\\#", "#").strip
        return nil if stripped.empty?

        tokens = stripped.split
        # shlex's own comment-line test is "first token is exactly #"; a
        # line like "#foo" falls through to the invalid-line path instead.
        return nil if tokens.first? == "#"

        index = tokens.index { |token| KEY_TYPES.includes?(token) }
        return nil unless index
        return nil if index + 1 >= tokens.size

        options = index > 0 ? parse_options(tokens[0...index].join(" ")) : [] of Tuple(String, String?)
        blob = tokens[index + 1]
        comment = index + 2 < tokens.size ? tokens[(index + 2)..].join(" ") : ""
        ParsedKey.new(options, tokens[index], blob, comment)
      end

      # Mirrors the Ansible module's parseoptions: split on commas that
      # aren't inside quotes, then "k=v" pairs (value kept verbatim,
      # quotes included) and bare "k" flags. Repeated names are kept, as
      # the module's keydict keeps them.
      private def self.parse_options(options : String) : Array(Tuple(String, String?))
        result = [] of Tuple(String, String?)
        split_outside_quotes(options).reject(&.empty?).each do |part|
          if eq = part.index('=')
            result << {part[0...eq], part[(eq + 1)..]}
          else
            result << {part, nil}
          end
        end
        result
      end

      private def self.split_outside_quotes(options : String) : Array(String)
        parts = [] of String
        current = IO::Memory.new
        quote = nil
        options.each_char do |character|
          if quote
            quote = nil if character == quote
            current << character
          elsif character == '"' || character == '\''
            quote = character
            current << character
          elsif character == ','
            parts << current.to_s
            current.clear
          else
            current << character
          end
        end
        parts << current.to_s
        parts
      end
    end
  end
end
