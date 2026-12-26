require "colorize"
require "./ansible_config"

module Krikri
  # The one colour decision of the Ansible-mirroring CLIs, after ansible's
  # utils/color.py. Crystal's own `Colorize` default is not it: it ignores
  # ANSIBLE_NOCOLOR and the ini, and wants stderr on a terminal too, while
  # ansible looks at stdout alone even for what it writes to stderr.
  module ColorMode
    def self.enabled?(stdout_tty : Bool = STDOUT.tty?) : Bool
      # force_color is checked last by ansible, so it beats every "no".
      return true if AnsibleConfig.force_color?
      return false if AnsibleConfig.nocolor? || !stdout_tty

      # ansible asks curses, which finds no colours for these.
      term = ENV["TERM"]?
      !(term.nil? || term.empty? || term == "dumb")
    end

    # Every `.colorize` call follows the global flag, so deciding once at
    # CLI startup covers them all.
    def self.apply : Nil
      Colorize.enabled = enabled?
    end
  end
end
