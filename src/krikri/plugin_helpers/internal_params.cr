require "set"

module Krikri
  module PluginHelpers
    # The single owner of krikri's engine-internal parameter-key namespace.
    #
    # The executor attaches bookkeeping keys to every plugin invocation
    # (_ansible_check_mode/_ansible_diff and other _ansible_* internal args,
    # _module_name/_verbosity/_environment, the remote-dispatch tty marker
    # __krikri_remote_tty, the raw/script pty markers, and the copy/assemble
    # cleanup and facts-session markers). Real ansible never hands those to a
    # module, so every argument-spec validator and module-arg builder must
    # ignore them; hand-rolled copies of the set drifted and each newly added
    # marker broke one more validator (issues #1771, #2976, #3178).
    module InternalParams
      # Keys the executor injects into plugin params. Real strips the
      # _ansible_* namespace generically before argspec validation (the
      # check_mode/diff_mode keys ride in there), while a user-supplied
      # check_mode is NOT in that namespace and fails validation like any
      # other unknown param.
      KEYS = Set{
        "_module_name",
        "_first_gather",
        "_environment",
        "_verbosity",
        "_rendered_from_template",
        "_content_checksum",
        "_template_surrogate_escape",
        "__original_src_basename",
        "__original_src_path",
        "__cleanup_after_copy",
        "__cleanup_after_copy_dir",
        "__cleanup_after_unarchive",
        "__cleanup_after_script",
        "__script_tmp_dir",
        "__script_ssh_addr",
        "__script_pty_term",
        "__raw_pty_merge",
        "__raw_pty_term",
        "__krikri_remote_tty",
        "__cleanup_after_assemble",
        "__assemble_staged_path",
        "__cleanup_after_patch_src",
        "__precomputed_match",
        "__precomputed_checksum",
        "_krikri_ssh_session",
        "_krikri_ssh_pty",
      }

      # Whether *key* sits in the _ansible_* internal-args namespace real
      # strips from module params.
      def self.ansible_namespace?(key : String) : Bool
        key.starts_with?("_ansible_")
      end

      # Whether *key* is krikri's own engine bookkeeping (never a task
      # argument).
      def self.engine_key?(key : String) : Bool
        key.starts_with?("__krikri_") || key.starts_with?("_krikri_") || KEYS.includes?(key)
      end

      # The one predicate every param validator and module-arg builder uses.
      def self.key?(key : String) : Bool
        ansible_namespace?(key) || engine_key?(key)
      end
    end
  end
end
