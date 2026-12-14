require "uri"
require "./config_parser"

module Krikri
  module Lookups
    # urllib's file: URL handler, as ansible.builtin.url's open_url leaves
    # it. The authority is a HOST, never a relative-path prefix, so
    # file://body.txt asks to open '' and fails; only an empty or
    # localhost host is stripped and an absolute path read. file:body.txt
    # (no //) stays relative. Failures carry urllib's own URLError text,
    # which ansible appends to "Failed lookup url for <url>".
    module FileUrl
      class Error < Exception
      end

      def self.file_url?(url : String) : Bool
        url.size >= 5 && url[0, 5].downcase == "file:"
      end

      def self.read(url : String) : String
        rest = url[5..]
        if rest.starts_with?("//")
          after = rest[2..]
          slash = after.index('/')
          path = slash ? after[slash..] : ""
        else
          path = rest
        end
        path = path.split('?', 2)[0].split('#', 2)[0]
        path = URI.decode(path)

        if File.directory?(path)
          raise Error.new("<urlopen error [Errno 21] Is a directory: #{ConfigParser.python_repr(path)}>")
        end
        begin
          File.read(path)
        rescue File::NotFoundError
          raise Error.new("<urlopen error [Errno 2] No such file or directory: #{ConfigParser.python_repr(path)}>")
        rescue File::AccessDeniedError
          raise Error.new("<urlopen error [Errno 13] Permission denied: #{ConfigParser.python_repr(path)}>")
        rescue ex : File::Error
          raise Error.new("<urlopen error #{ConfigParser.python_repr(ex.message.to_s)}>")
        end
      end
    end
  end
end
