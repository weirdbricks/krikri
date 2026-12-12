require "json"
require "../base_plugin"
require "./postgresql_connection"

module Krikri
  module PluginHelpers
    # Shared PluginResult construction for the DB-family plugins'
    # connection/query failure rescues (mysql_*, postgresql_*). The
    # rescue CLAUSES must stay per-plugin (Crystal needs the concrete
    # exception type at each site: DB::ConnectionRefused, PQ::PQError,
    # MySql::Connection::PacketError), but the message shapes were
    # seven hand-copied pairs - a format tweak (adding rc, redacting a
    # URI) had to land seven times. One implementation now. The mysql_*
    # modules' own connection wrappers live in MysqlConnection, which owns
    # the connector/option-file wording they branch on.
    module DbErrors
      # community.postgresql's connect_to_db() wraps every failed
      # connect in module.fail_json(msg="unable to connect to database:
      # %s"), where the detail is libpq's own connection-error text -
      # not anything Crystal words itself. The plugin's raw params
      # hash is passed so the message can quote the host/port or
      # socket path the plugin actually dialed.
      def self.pg_connection_failed(ex : DB::ConnectionRefused, params : Hash(String, String)) : PluginResult
        detail = PostgresqlConnection.libpq_connect_error(
          ex, PostgresqlConnection.effective_target(params),
          timeout_set: !PostgresqlConnection.connect_timeout(params).nil?,
        )
        PluginResult.new(changed: false, failed: true, msg: "unable to connect to database: #{detail}")
      end

      # "PostgreSQL error: ..." / "MySQL error: ..." shape - for the
      # dialect's own query-error exception raised mid-session.
      def self.query_failed(ex : Exception, server : String) : PluginResult
        PluginResult.new(changed: false, failed: true, msg: "#{server} error: #{ex.message}")
      end

      # The errnos community.mysql's failure wrappers show in PyMySQL's
      # str(Exception) form. The vendored driver drops the server's errno
      # when it raises (handle_err_packet keeps only the message), so each
      # one is reconstructed from the server's own - version-stable,
      # user-visible - message text. Only messages whose errno is fixed by
      # the server's error catalog are listed: anything else keeps
      # krikri's generic "MySQL error: ..." shape rather than inventing a
      # number real would not have printed.
      ER_ACCESS_DENIED        = 1045
      ER_DBACCESS_DENIED      = 1044
      ER_ACCESS_DENIED_NO_PW  = 1698
      ER_BAD_DB               = 1049
      ER_PARSE                = 1064
      ER_UNKNOWN_CHARSET      = 1115
      ER_NO_SUCH_TABLE        = 1146
      ER_NO_SUCH_GRANT        = 1141
      ER_PLUGIN_IS_NOT_LOADED = 1524
      ER_PASSWORD_FORMAT      = 1827

      # pymysql's str(Exception) for a server error: "(<errno>, \"<server
      # message>\")" - what to_native(e) renders inside every
      # community.mysql fail_json. nil when the message is not one whose
      # errno can be reconstructed deterministically.
      def self.pymysql_error(message : String) : String?
        errno = case message
                when /\AAccess denied for user '.+'@'.+' to database '.+'\z/
                  ER_DBACCESS_DENIED
                when /\AAccess denied for user '.+'@'.+' \(using password: (?:YES|NO)\)\z/
                  ER_ACCESS_DENIED
                when /\AAccess denied for user '.+'@'.+'\z/
                  # No "(using password: ...)" suffix: the account's plugin
                  # refused the password path outright (auth_socket and
                  # friends), which the server reports as 1698 - live on
                  # MariaDB's dual-auth root@localhost.
                  ER_ACCESS_DENIED_NO_PW
                when /\AUnknown database '.+'\z/
                  ER_BAD_DB
                when /\AYou have an error in your SQL syntax; /
                  ER_PARSE
                when /\AUnknown character set: '.+'\z/
                  ER_UNKNOWN_CHARSET
                when /\ATable '.+' doesn't exist\z/
                  ER_NO_SUCH_TABLE
                when /\AThe password hash doesn't have the expected format\.\z/
                  ER_PASSWORD_FORMAT
                when /\AThere is no such grant defined for user '.+' on host '.+'\z/
                  # MySQL 8.4 (unlike 8.0) rejects a bare `REVOKE GRANT
                  # OPTION ON db.*` with this even when the account holds
                  # the option - where real's own privilege handling hits
                  # the same server rejection and fails the task
                  # (live-verified both servers).
                  ER_NO_SUCH_GRANT
                when /\APlugin '.+' is not loaded\z/
                  ER_PLUGIN_IS_NOT_LOADED
                end
        return nil unless errno
        "(#{errno}, #{python_str_repr(message)})"
      end

      # Python's repr of a str, the quoting pymysql's tuple form carries:
      # double-quoted with backslash escaping.
      def self.python_str_repr(s : String) : String
        # Control characters escape as Python does, so a raw newline in a
        # server message cannot break the one-line tuple text.
        escaped = String.build do |io|
          s.each_char do |char|
            case char
            when '\\' then io << "\\\\"
            when '"'  then io << "\\\""
            when '\n' then io << "\\n"
            when '\r' then io << "\\r"
            when '\t' then io << "\\t"
            else
              if char.ord < 0x20 || char.ord == 0x7F
                io << "\\x" << char.ord.to_s(16).rjust(2, '0')
              else
                io << char
              end
            end
          end
        end
        "\"#{escaped}\""
      end
    end
  end
end
