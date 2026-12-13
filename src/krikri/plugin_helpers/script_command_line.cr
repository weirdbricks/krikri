# How ansible-core 2.21.6's script ACTION reads its command line, shared by
# the executor's controller-side src resolution and plugins/script.cr's own
# execution (issue #2559).
#
# Real script.py does:
#
#   parts = shlex.split(raw_params.strip())
#   source = parts[0]
#   ...
#   target_command = raw_params.strip().replace(parts[0], tmp_src)
#
# so the leading path may be quoted (the module documentation says a path
# with spaces must be quoted) and the remainder of the command keeps its
# own quoting untouched. Krikri's old plain whitespace split took the first
# whitespace-delimited word as the path, so `script: '"files/hello world.sh"
# arg'` looked for a file named `"files/hello` and failed the task where
# real runs the script.
require "../shell"

module Krikri
  module PluginHelpers
    module ScriptCommandLine
      # Python shlex.split raises ValueError("No closing quotation") for an
      # unterminated quote, which real's action lets escape as a controller
      # exception ("Task failed: No closing quotation"). Shell.shlex_split
      # tolerates it, so detect it first.
      class NoClosingQuotation < Exception
        def initialize
          super("No closing quotation")
        end
      end

      # Path plus arguments as argv tokens, Python shlex.split posix mode.
      def self.split(raw : String) : Array(String)
        reject_unbalanced_quotes(raw)
        Shell.shlex_split(raw)
      end

      # Real's target_command: the raw command with EVERY occurrence of the
      # path token replaced by the staged copy (String#replace, not just the
      # leading word), leaving the user's own quoting around it in place.
      def self.replace_path(raw : String, path_token : String, replacement : String) : String
        return raw if path_token.empty?
        raw.gsub(path_token) { replacement }
      end

      private def self.reject_unbalanced_quotes(raw : String) : Nil
        in_single = false
        in_double = false
        escaped = false
        raw.each_char do |char|
          if escaped
            escaped = false
          elsif in_single
            in_single = false if char == '\''
          elsif in_double
            if char == '\\'
              escaped = true
            elsif char == '"'
              in_double = false
            end
          elsif char == '\''
            in_single = true
          elsif char == '"'
            in_double = true
          elsif char == '\\'
            escaped = true
          end
        end
        raise NoClosingQuotation.new if in_single || in_double
      end
    end
  end
end
