module Krikri
  module PluginHelpers
    # PostgresqlRoleFlags - pure logic for parsing/rendering/comparing a
    # postgresql_user `role_attr_flags:` string. No I/O - postgresql_user.cr
    # does the actual CREATE/ALTER ROLE and pg_roles lookups.
    module PostgresqlRoleFlags
      FLAGS = %w[LOGIN CREATEDB CREATEROLE SUPERUSER INHERIT REPLICATION BYPASSRLS]

      # community.postgresql's own InvalidFlagsError wording, raised from
      # parse_role_attrs over the set's difference from its valid-flag
      # whitelist. Only reachable once a server connection is open: the
      # module parses role_attr_flags after connect_to_db and
      # get_server_version (issue #2187).
      class InvalidFlagsError < Exception
        getter flags : Array(String)

        def initialize(@flags : Array(String))
          super("Invalid role_attr_flags specified: #{@flags.join(" ")}")
        end
      end

      # Parses "LOGIN,CREATEDB,NOSUPERUSER" (Ansible's own
      # role_attr_flags: format) into {"LOGIN" => true, "CREATEDB" => true,
      # "SUPERUSER" => false}.
      def self.parse(spec : String) : Hash(String, Bool)
        flags = Hash(String, Bool).new
        invalid = [] of String

        spec.split(',').map(&.strip).reject(&.empty?).each do |token|
          upcased = token.upcase
          negated = upcased.starts_with?("NO")
          flag = negated ? upcased[2..] : upcased

          unless FLAGS.includes?(flag)
            invalid << upcased
            next
          end
          flags[flag] = !negated
        end

        # Real diffs the spellings it was given against a whitelist that
        # holds both "LOGIN" and "NOLOGIN", so it echoes the NO-prefixed
        # form back rather than the stripped one.
        raise InvalidFlagsError.new(invalid) unless invalid.empty?

        flags
      end

      # Renders {"LOGIN" => true, "SUPERUSER" => false} into
      # "LOGIN NOSUPERUSER" for a CREATE/ALTER ROLE statement.
      def self.to_sql(flags : Hash(String, Bool)) : String
        flags.map { |flag, value| value ? flag : "NO#{flag}" }.join(" ")
      end

      # The pg_roles column backing a given flag - verified against a real
      # PostgreSQL 17 server's pg_roles view.
      def self.column_for(flag : String) : String
        case flag
        when "LOGIN"       then "rolcanlogin"
        when "CREATEDB"    then "rolcreatedb"
        when "CREATEROLE"  then "rolcreaterole"
        when "SUPERUSER"   then "rolsuper"
        when "INHERIT"     then "rolinherit"
        when "REPLICATION" then "rolreplication"
        when "BYPASSRLS"   then "rolbypassrls"
        else                    raise "unknown role attribute flag: #{flag.inspect}"
        end
      end
    end
  end
end
