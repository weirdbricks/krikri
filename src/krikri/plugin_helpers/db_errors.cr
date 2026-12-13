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
      ER_NO_DB                = 1046
      ER_PARSE                = 1064
      ER_DUP_ENTRY            = 1062
      ER_UNKNOWN_CHARSET      = 1115
      ER_NO_SUCH_TABLE        = 1146
      ER_NO_SUCH_GRANT        = 1141
      ER_UNKNOWN_SYSTEM_VAR   = 1193
      ER_BAD_FIELD_ERROR      = 1054
      ER_BAD_NULL_ERROR       = 1048
      ER_NO_DEFAULT_FOR_FIELD = 1364
      ER_NO_REFERENCED_ROW_2  = 1452
      ER_PLUGIN_IS_NOT_LOADED = 1524
      # The SET GLOBAL/PERSIST rejections mysql_variables' setvariable
      # puts in its msg as str(OperationalError); live-verified on MySQL
      # 8.4 (a session-only variable, a wrong value, a wrong type and a
      # read-only variable).
      ER_LOCAL_VARIABLE      = 1228
      ER_WRONG_VALUE_FOR_VAR = 1231
      ER_WRONG_TYPE_FOR_VAR  = 1232
      ER_GLOBAL_LOCAL_VAR    = 1238
      ER_PASSWORD_FORMAT     = 1827
      # MariaDB's own wording for the same rejection (a different errno and
      # message than MySQL 8's 1827 above).
      ER_PASSWORD_FORMAT_ALT = 1372

      # pymysql's str(Exception) for a server error: "(<errno>, \"<server
      # message>\")" - what to_native(e) renders inside every
      # community.mysql fail_json. nil when the message is not one whose
      # errno can be reconstructed deterministically.
      def self.pymysql_error(message : String) : String?
        errno = connection_errno(message) || statement_errno(message)
        return nil unless errno
        "(#{errno}, #{python_str_repr(message)})"
      end

      # The errnos the mysql_* connect handshake and login paths raise.
      private def self.connection_errno(message : String) : Int32?
        case message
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
        when /\AUnknown character set: '.+'\z/
          ER_UNKNOWN_CHARSET
        when /\ATable '.+' doesn't exist\z/
          ER_NO_SUCH_TABLE
        when /\AThe password hash doesn't have the expected format\.\z/
          ER_PASSWORD_FORMAT
        when /\APassword hash should be a 41-digit hexadecimal number\z/
          ER_PASSWORD_FORMAT_ALT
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
      end

      # The errnos a statement raised mid-session can carry (mysql_variables
      # puts str(OperationalError) in its msg, so a failed SET's own text is
      # the whole message).
      private def self.statement_errno(message : String) : Int32? # ameba:disable Metrics/CyclomaticComplexity
        case message
        when /\AYou have an error in your SQL syntax; /
          ER_PARSE
        when /\ANo database selected\z/
          ER_NO_DB
        when /\ADuplicate entry '.+' for key '.+'\z/
          ER_DUP_ENTRY
        when /\AUnknown column '.+' in '.+'\z/
          ER_BAD_FIELD_ERROR
        when /\AColumn '.+' cannot be null\z/
          ER_BAD_NULL_ERROR
        when /\AField '.+' doesn't have a default value\z/
          ER_NO_DEFAULT_FOR_FIELD
        when /\ACannot add or update a child row: a foreign key constraint fails \(/
          ER_NO_REFERENCED_ROW_2
        when /\AVariable '.+' is a SESSION variable and can't be used with SET (?:GLOBAL|PERSIST|PERSIST_ONLY)\z/
          ER_LOCAL_VARIABLE
        when /\AUnknown system variable '.+'\z/
          ER_UNKNOWN_SYSTEM_VAR
        when /\AVariable '.+' can't be set to the value of '.+'\z/
          ER_WRONG_VALUE_FOR_VAR
        when /\AIncorrect argument type to variable '.+'\z/
          ER_WRONG_TYPE_FOR_VAR
        when /\AVariable '.+' is a read only variable\z/
          ER_GLOBAL_LOCAL_VAR
        end
      end

      # Python's repr of a str, the quoting pymysql's tuple form carries:
      # single-quoted unless the text holds a single quote and no double
      # quote (then double-quoted), with backslash escaping - that is how
      # str((errno, message)) renders, so "No database selected" keeps its
      # single quotes while "Table 'x' doesn't exist" switches to double.
      def self.python_str_repr(s : String) : String
        quote = s.includes?('\'') && !s.includes?('"') ? '"' : '\''
        # Control characters escape as Python does, so a raw newline in a
        # server message cannot break the one-line tuple text.
        escaped = String.build do |io|
          s.each_char do |char|
            case char
            when '\\'  then io << "\\\\"
            when '\n'  then io << "\\n"
            when '\r'  then io << "\\r"
            when '\t'  then io << "\\t"
            when quote then io << '\\' << char
            else
              if char.ord < 0x20 || char.ord == 0x7F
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
