module Krikri
  module PluginHelpers
    # Deb822RepositoryContent - pure logic for rendering a deb822_
    # repository:'s `.sources` file content. No I/O here - the plugin
    # itself handles file writing/signed_by fetching.
    #
    # Field ORDER is Ansible.builtin.deb822_repository's own
    # `for key, value in sorted(params.items())` - alphabetical by the
    # underlying PYTHON PARAM NAME, not by DEB822 field name and not any
    # fixed/declared order - verified directly against a real
    # `ansible-playbook -vvv` run's own `repo:` return value, not
    # assumed from source alone. This matters for idempotency: a file
    # Ansible itself wrote and a file this plugin writes must line
    # up byte-for-byte, or a warm rerun against an already-real-Ansible-
    # managed file would spuriously report changed on line-order alone.
    module Deb822RepositoryContent
      # python-debian's Deb822.dump() field label, from the module's own
      # format_field_name: X-Repolib-Name / URIs are special-cased, every
      # other param is param.replace('_', '-').title().
      def self.field_name(param : String) : String
        case param
        when "name" then "X-Repolib-Name"
        when "uris" then "URIs"
        else
          param.gsub('_', '-').split('-').map(&.capitalize).join('-')
        end
      end

      # *values* is {param_name => field value}, already converted by the
      # caller (bool -> "yes"/"no", lists space-joined, multi-line values
      # folded, etc). The spacing is Deb822.dump's own: a value that is
      # empty or starts with a newline gets NO space after the colon
      # ("Signed-By:" on its own line), every other value does.
      def self.render(values : Hash(String, String)) : String
        String.build do |io|
          values.to_a.sort_by(&.first).each do |(param, value)|
            io << field_name(param) << ':'
            io << ' ' unless value.empty? || value.starts_with?('\n')
            io << value << '\n'
          end
        end
      end
    end
  end
end
