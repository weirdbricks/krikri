module Krikri
  module PluginHelpers
    # SelinuxConfig - the pure parts of ansible.posix.selinux shared by
    # the plugin, matched to the module's own shapes (issue #2572):
    #
    # - get_config_state/get_config_policy read the FIRST line matching
    #   `^SELINUX=.*$` / `^SELINUXTYPE=.*$` (anchored, no stripping, no
    #   quote handling) and return everything after the first `=`,
    #   stripped - so `SELINUX =disabled` and `#SELINUX=` never match,
    #   a quoted `"enforcing"` reads back WITH its quotes, and a missing
    #   line yields Python's None (rendered "None" in the messages,
    #   nil here).
    # - A policy whose /etc/selinux/<policy>/policy path does not exist
    #   is rejected ("Policy <p> does not exist in /etc/selinux/") -
    #   but only when the module is actually about to rewrite
    #   SELINUXTYPE (set_config_policy), never in check mode, which
    #   exits changed=true before reaching it.
    module SelinuxConfig
      # Python str(None) as the real messages interpolate a missing
      # config value ("Config SELinux state changed from 'None' to ...").
      def self.python_none(value : String?) : String
        value || "None"
      end

      def self.extract_value(lines : Array(String), key : String) : String?
        lines.each do |line|
          next unless line.starts_with?("#{key}=")
          return line.split('=', 2)[1].strip
        end
        nil
      end

      def self.policy_exists_error(policy : String) : String?
        unless File.exists?("/etc/selinux/#{policy}/policy")
          return "Policy #{policy} does not exist in /etc/selinux/"
        end
        nil
      end
    end
  end
end
