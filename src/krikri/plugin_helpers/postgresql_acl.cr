module Krikri
  module PluginHelpers
    # PostgresqlAcl - pure logic for parsing a PostgreSQL ACL array (the
    # `relacl`/`nspacl`/`datacl` columns of `pg_class`/`pg_namespace`/
    # `pg_database`, cast to `::text` in the query so the driver hands
    # back a plain string rather than needing a native `aclitem[]`
    # codec) and mapping privilege names to their single-letter codes.
    # No I/O - postgresql_privs.cr does the actual GRANT/REVOKE and ACL
    # lookups.
    #
    # Format verified against a real PostgreSQL 17 server, not assumed
    # from docs: `{postgres=arwdDxtm/postgres,bob=rw/postgres,alice=r*/postgres}`
    # - comma-separated `grantee=privs/grantor` entries inside `{}`;
    # an empty grantee (`=r/postgres`) means the `PUBLIC` pseudo-role; a
    # `*` immediately following a privilege letter means that specific
    # privilege carries `WITH GRANT OPTION` (not a whole-entry flag - two
    # privileges on the same entry can differ, e.g. `r*w` is SELECT
    # WITH GRANT OPTION plus a plain UPDATE).
    module PostgresqlAcl
      # Privilege name -> single-letter ACL code, per object type. Real
      # PostgreSQL's own privilege letters (see the GRANT/`\dp` docs),
      # verified against actual `relacl`/`nspacl`/`datacl` output rather
      # than assumed. `MAINTAIN` (PostgreSQL 17+) is included for
      # `table`/`sequence` since it's harmless to recognize even on an
      # older server (a request for it there would just fail with the
      # server's own "unrecognized privilege" error, same as any other
      # server-version-specific privilege).
      PRIV_LETTERS = {
        "table" => {
          "SELECT" => 'r', "INSERT" => 'a', "UPDATE" => 'w', "DELETE" => 'd',
          "TRUNCATE" => 'D', "REFERENCES" => 'x', "TRIGGER" => 't', "MAINTAIN" => 'm',
        },
        "sequence"             => {"SELECT" => 'r', "UPDATE" => 'w', "USAGE" => 'U'},
        "schema"               => {"CREATE" => 'C', "USAGE" => 'U'},
        "database"             => {"CREATE" => 'C', "CONNECT" => 'c', "TEMPORARY" => 'T', "TEMP" => 'T'},
        "language"             => {"USAGE" => 'U'},
        "tablespace"           => {"CREATE" => 'C'},
        "type"                 => {"USAGE" => 'U'},
        "foreign_data_wrapper" => {"USAGE" => 'U'},
        "foreign_server"       => {"USAGE" => 'U'},
        # function/procedure share one ACL column (`pg_proc.proacl`) and
        # one privilege; they differ only in `prokind` and in the SQL
        # keyword used to name them.
        "function"  => {"EXECUTE" => 'X'},
        "procedure" => {"EXECUTE" => 'X'},
        # PostgreSQL 15+ only (`pg_parameter_acl` doesn't exist before
        # that) - verified against a real PostgreSQL 17 server, not
        # assumed. `ALTER_SYSTEM` (the name Ansible's own
        # VALID_PRIVS uses, since privilege names can't contain spaces
        # as bare identifiers) maps to the real two-word SQL privilege
        # `ALTER SYSTEM` - see PostgresqlPrivsPlugin#sql_priv_list for
        # where the underscore gets turned back into a space when
        # building the actual GRANT/REVOKE statement.
        "parameter" => {"SET" => 's', "ALTER_SYSTEM" => 'A'},
      }

      # "ALL" expands to every privilege real PostgreSQL
      # grants under `GRANT ALL ON <type> ... `for that object type -
      # deliberately excludes `MAINTAIN` for `table`/`sequence` even
      # though it's a real privilege letter above, matching real
      # PostgreSQL's own `GRANT ALL` behavior verified against a real
      # server (ALL does not imply MAINTAIN pre-17, and even on 17 the
      # module's own real-Ansible behavior this codebase matches doesn't
      # special-case it in ALL's expansion either).
      # A lookup table rather than a case/when chain, same reasoning as
      # PostgresqlPrivsPlugin::OBJECT_KINDS - keeps this well under
      # ameba's cyclomatic-complexity budget regardless of how many
      # object types get added.
      ALL_PRIVS = {
        "table"      => %w[SELECT INSERT UPDATE DELETE TRUNCATE REFERENCES TRIGGER],
        "sequence"   => %w[SELECT UPDATE USAGE],
        "schema"     => %w[CREATE USAGE],
        "database"   => %w[CREATE CONNECT TEMPORARY],
        "language"   => %w[USAGE],
        "tablespace" => %w[CREATE],
        "type"       => %w[USAGE],

        "foreign_data_wrapper" => %w[USAGE],
        "foreign_server"       => %w[USAGE],
        "function"             => %w[EXECUTE],
        "procedure"            => %w[EXECUTE],
        "parameter"            => %w[SET ALTER_SYSTEM],
      }

      def self.all_privs(type : String) : Array(String)
        ALL_PRIVS[type]? || raise "unknown privilege type: #{type.inspect}"
      end

      # Splits a comma-separated privs: list into individual privilege
      # names, expanding a lone "ALL" against the set for *type*.
      # community.postgresql builds its privilege set as
      # `{pr.upper() for pr in privs.split(',')}` - no stripping, no
      # dropping of empties - and "ALL PRIVILEGES" is not a member of
      # its VALID_PRIVS, so it lands in the invalid-privileges message
      # rather than expanding (verified against real 4.2.0 on PG 17).
      # The names themselves are deliberately NOT checked against
      # VALID_PRIVS here: that check only runs after connecting, and a
      # name valid globally but not for this type is refused later, by
      # the server, when the built GRANT executes.
      def self.expand_privs(type : String, privs : String) : Array(String)
        names = privs.split(',').map(&.upcase)

        if names.size == 1 && names[0] == "ALL"
          return all_privs(type)
        end

        names
      end

      def self.letter_for(type : String, priv : String) : Char
        (PRIV_LETTERS[type]? || raise "unsupported type for postgresql_privs: #{type.inspect}")[priv]? ||
          raise "unknown #{type} privilege: #{priv.inspect}"
      end

      # community.postgresql's VALID_DEFAULT_OBJS - which privileges
      # each ALTER DEFAULT PRIVILEGES object class accepts. An absent
      # class unions the four non-SCHEMAS sets, matching the module's
      # VALID_DEFAULT_OBJS.pop('SCHEMAS') before its ALL_DEFAULT
      # validation.
      DEFAULT_PRIVS_BY_CLASS = {
        "TABLES"    => %w[ALL SELECT INSERT UPDATE DELETE TRUNCATE REFERENCES TRIGGER MAINTAIN],
        "SEQUENCES" => %w[ALL SELECT UPDATE USAGE],
        "FUNCTIONS" => %w[ALL EXECUTE],
        "TYPES"     => %w[ALL USAGE],
        "SCHEMAS"   => %w[CREATE USAGE],
      }

      def self.default_privs_valid_for(privs : Array(String), classes : Array(String)) : Array(String)
        classes.select do |cls|
          privs.all? { |priv| DEFAULT_PRIVS_BY_CLASS[cls].includes?(priv) }
        end
      end

      record Grant, letter : Char, grant_option : Bool

      # Parses a `relacl`/`nspacl`/`datacl` `::text` value into
      # {grantee_name => {letter => grant_option}}. `PUBLIC`'s entry (an
      # empty grantee before the `=`) is keyed under the literal string
      # "PUBLIC" for callers' convenience, not "". `nil`/empty input (a
      # SQL NULL ACL column, meaning no explicit grants exist yet beyond
      # the object's implicit owner/PUBLIC defaults) parses to an empty
      # hash - every privilege then reads as "not granted", which is the
      # correct default for GRANT idempotency purposes here even though
      # it doesn't reflect PostgreSQL's own implicit-default grants
      # (documented simplification, matching how postgresql_user.cr
      # already doesn't compare against inherited role membership either).
      def self.parse(acl_text : String?) : Hash(String, Hash(Char, Bool))
        result = Hash(String, Hash(Char, Bool)).new
        return result if acl_text.nil? || acl_text.empty?

        inner = acl_text.strip
        inner = inner[1..-2] if inner.starts_with?('{') && inner.ends_with?('}')
        return result if inner.empty?

        split_entries(inner).each do |entry|
          parsed = parse_entry(entry)
          next unless parsed
          grantee_raw, rest = parsed
          privs_part = rest.split('/', 2)[0]
          grantee = grantee_raw.empty? ? "PUBLIC" : grantee_raw

          privs = result[grantee] ||= Hash(Char, Bool).new
          i = 0
          while i < privs_part.size
            letter = privs_part[i]
            grant_option = i + 1 < privs_part.size && privs_part[i + 1] == '*'
            privs[letter] = grant_option
            i += grant_option ? 2 : 1
          end
        end

        result
      end

      # Splits the comma-separated aclitem list - PostgreSQL array-text
      # rules, not bare commas: an element containing anything outside an
      # identifier's safe set (a quoted role name is enough to trigger
      # this) is wrapped in its own double quotes with every embedded
      # quote backslash-escaped (a role named `ro"le-x` renders as
      # `"\"ro\"\"le-x\"=U/grantor"`), so a plain `String#split(',')`
      # isn't safe and the wrapping/escaping has to be undone here to
      # yield the raw aclitem text (`"ro""le-x"=U/grantor`).
      private def self.split_entries(inner : String) : Array(String)
        entries = [] of String
        current = String::Builder.new
        in_quotes = false
        i = 0

        while i < inner.size
          char = inner[i]
          if char == '\\' && in_quotes && i + 1 < inner.size
            current << inner[i + 1]
            i += 2
          elsif char == '"'
            in_quotes = !in_quotes
            i += 1
          elsif char == ',' && !in_quotes
            entries << current.to_s
            current = String::Builder.new
            i += 1
          else
            current << char
            i += 1
          end
        end

        last = current.to_s
        entries << last unless last.empty?
        entries
      end

      # Splits one aclitem into {grantee, "=privs/grantor" part}. The
      # grantee is either a bare name (up to the `=`) or a double-quoted
      # identifier whose embedded quotes are doubled - a quoted grantee
      # may itself contain `=` characters (`"a=b"=U/x`), so the split
      # has to respect the quoting rather than cut at the first `=`.
      # The grantee is returned *unquoted*, keyed exactly the way callers
      # look grants up (by the same role name the GRANT was issued for -
      # a quoted role name keeps its case, so quoting must round-trip,
      # not just survive). Returns nil for a structurally impossible
      # entry rather than guessing.
      private def self.parse_entry(entry : String) : {String, String}?
        return quoted_grantee_entry(entry) if entry.starts_with?('"')

        eq = entry.index('=')
        return nil unless eq
        {entry[0...eq], entry[(eq + 1)..]}
      end

      private def self.quoted_grantee_entry(entry : String) : {String, String}?
        name = String::Builder.new
        i = 1
        while i < entry.size
          if entry[i] == '"'
            if i + 1 < entry.size && entry[i + 1] == '"'
              name << '"'
              i += 2
            else
              i += 1
              break
            end
          else
            name << entry[i]
            i += 1
          end
        end

        return nil if i >= entry.size || entry[i] != '='
        {name.to_s, entry[(i + 1)..]}
      end

      def self.has_privilege?(parsed : Hash(String, Hash(Char, Bool)), grantee : String, letter : Char) : Bool
        parsed[grantee]?.try(&.has_key?(letter)) || false
      end

      def self.has_grant_option?(parsed : Hash(String, Hash(Char, Bool)), grantee : String, letter : Char) : Bool
        parsed[grantee]?.try { |privs| privs[letter]? } || false
      end
    end
  end
end
