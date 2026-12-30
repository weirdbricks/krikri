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
      # Path plus arguments as argv tokens, Python shlex.split posix mode.
      # Malformed quoting raises Shell::ShlexError with shlex's own ValueError
      # text, which real's action lets escape as a controller exception
      # ("Task failed: No closing quotation" / "No escaped character").
      def self.split(raw : String) : Array(String)
        Shell.shlex_split(raw)
      end

      # Real's target_command: the raw command with EVERY occurrence of the
      # path token replaced by the staged copy (String#replace, not just the
      # leading word), leaving the user's own quoting around it in place.
      def self.replace_path(raw : String, path_token : String, replacement : String) : String
        return raw if path_token.empty?
        raw.gsub(path_token) { replacement }
      end
    end
  end
end
