module Krikri
  module PluginHelpers
    # Python's posixpath helpers that find's result paths depend on. Kept
    # beside the find plugin rather than reusing FilterCore#normpath: that
    # one is for template filters and collapses the POSIX special case of
    # exactly two leading slashes, which os.path.normpath preserves.
    module PythonPath
      extend self

      def normpath(path : String) : String # ameba:disable Metrics/CyclomaticComplexity
        return "." if path.empty?
        initial_slashes = 0
        if path.starts_with?("//") && !path.starts_with?("///")
          initial_slashes = 2
        elsif path.starts_with?('/')
          initial_slashes = 1
        end
        parts = [] of String
        path.split('/').each do |part|
          next if part.empty? || part == "."
          if part == ".."
            if !parts.empty? && parts.last != ".."
              parts.pop
            elsif initial_slashes == 0
              parts << part
            end
          else
            parts << part
          end
        end
        joined = parts.join('/')
        result = if initial_slashes > 0
                   "/" * initial_slashes + joined
                 else
                   joined
                 end
        result.empty? ? "." : result
      end
    end
  end
end
