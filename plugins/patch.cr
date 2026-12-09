#!/usr/bin/env crystal

# patch module (ansible.posix.patch) - applies a patch file with GNU
# patch. Ported from the collection's own module source (patch.py, and its
# action plugin for the controller-side `src:` lookup).
#
# Found via issue #2484: juju4.ipsumdump's "Focal | patch SIOCGSTAMP for
# latest kernel headers" was dropped as an unimplemented plugin (a
# `skipping:` line plus the exit-4 warning) where real ansible patched the
# source and the role's `make` then compiled it. Without the patch the
# compile failed with SIOCGSTAMP undeclared, which diverged every later
# task in juju4.zeek.
#
# Semantics are the module's own, in its order:
# - src must be readable, dest writable, basedir present (each has its own
#   message, checked in this order);
# - an ABSENT basedir defaults to dirname(dest);
# - `patch` is resolved through the target's PATH (not required - the
#   module's own "patch command not found" message is what a miss prints);
# - idempotency is a REVERSE dry run: patch already present answers rc 0,
#   so the task is `changed: false` and nothing is written;
# - otherwise the patch is applied (`--forward --batch
#   --reject-file=-`), a non-zero rc fails with patch's own stderr (or
#   stdout when stderr is empty) and --check runs the same command as a
#   dry run so the task still reports changed without touching a file.
#
# The action plugin half (looking src up in files/ for remote_src: false
# and transferring it) is TaskExecutor#stage_patch_src - this plugin only
# ever sees a src path that exists wherever it is executing.

require "json"
require "../src/krikri/base_plugin"

module Krikri
  class PatchPlugin < BasePlugin
    def execute : PluginResult
      begin
        run_patch
      ensure
        cleanup_staged_src
      end
    end

    private def run_patch : PluginResult
      resolve_param_aliases!({
        "src"  => ["patchfile"],
        "dest" => ["originalfile"],
      })
      src = @params["src"]?.presence
      src = nil if src == Krikri::NONE_SENTINEL
      return fail_with("missing required arguments: src") if src.nil? || src.empty?

      run_with_inputs(src, @params["dest"]?.presence, @params["basedir"]?.presence)
    end

    private def run_with_inputs(src : String, dest : String?, basedir : String?) : PluginResult
      return fail_with("one of the following is required: dest, basedir") if dest.nil? && basedir.nil?
      if message = input_failure(src, dest, basedir)
        return fail_with(message)
      end

      patch_bin = find_required_binary("patch")
      return fail_with("patch command not found") unless patch_bin

      apply_or_report(patch_bin, src, dest, basedir)
    end

    # An absent basedir defaults to dirname(dest) - the module's own default.
    private def apply_or_report(patch_bin : String, src : String, dest : String?, basedir : String?) : PluginResult
      patch_file = File.expand_path(src)
      directory = basedir || dest.try { |value| File.dirname(value) } || ""
      strip = @params["strip"]?.try(&.to_i?) || 0
      state = @params["state"]?.presence || "present"

      return PluginResult.new(changed: false, failed: false) if already_applied?(patch_bin, patch_file, directory, dest, strip, state)

      failure = apply_patch(patch_bin, patch_file, directory, dest, strip, state)
      failure || PluginResult.new(changed: true, failed: false)
    end

    # The module's own input checks, in its order: a readable patch file, a
    # writable dest (when given), an existing basedir (when given). Returns
    # the failing message, nil when the inputs are fine.
    private def input_failure(src : String, dest : String?, basedir : String?) : String?
      return "src #{src} doesn't exist or not readable" unless File.readable?(src)
      return "dest #{dest} doesn't exist or not writable" if dest && !File.writable?(dest)
      # os.path.exists, which a regular file satisfies too: real hands it to
      # patch's --directory and lets patch itself complain.
      return "basedir #{basedir} doesn't exist" if basedir && !File.exists?(basedir)
      nil
    end

    # patch.py's is_already_applied: a reverse (state=present) or forward
    # (state=absent) dry run of the same patch. A clean rc means the tree
    # is already in the requested shape.
    private def already_applied?(patch_bin : String, patch_file : String, basedir : String,
                                 dest : String?, strip : Int32, state : String) : Bool
      args = common_args(patch_file, basedir, strip)
      args << "--dry-run"
      append_shared_flags(args, dest)
      args << "--reverse" if state == "present"
      run_patch_command(patch_bin, args)[:exit_code] == 0
    end

    # Returns a failed result when patch rejects the file, nil on success.
    private def apply_patch(patch_bin : String, patch_file : String, basedir : String,
                            dest : String?, strip : Int32, state : String) : PluginResult?
      # --batch and --reject-file=- keep patch from asking questions or
      # leaving .rej files behind, exactly as the module's own invocation.
      args = common_args(patch_file, basedir, strip, ["--batch", "--reject-file=-"])
      args << "--dry-run" if true?(@params["_ansible_check_mode"]?)
      append_shared_flags(args, dest)
      args << "--backup" << "--version-control=numbered" if true?(@params["backup"]?)
      args << "--reverse" if state == "absent"

      result = run_patch_command(patch_bin, args)
      return nil if result[:exit_code] == 0

      # The module raises PatchError(err or out) - Python truthiness, so an
      # empty stderr falls back to stdout.
      message = result[:stderr].empty? ? result[:stdout] : result[:stderr]
      fail_with(message)
    end

    # The options both invocations take the same way: the target file (when
    # `dest:` was given) and the two whitespace/line-ending switches.
    private def append_shared_flags(args : Array(String), dest : String?) : Nil
      args << "--binary" if true?(@params["binary"]?)
      args << "--ignore-whitespace" if true?(@params["ignore_whitespace"]?)
      dest.try { |value| args << value }
    end

    private def common_args(patch_file : String, basedir : String, strip : Int32, extra : Array(String) = [] of String) : Array(String)
      ["--quiet", "--forward"] + extra + [
        "--strip=#{strip}",
        "--directory=#{basedir}",
        "--input=#{patch_file}",
      ]
    end

    private def run_patch_command(patch_bin : String, args : Array(String)) : NamedTuple(exit_code: Int32, stdout: String, stderr: String)
      command = ([patch_bin] + args).map { |part| shell_single_quote(part) }.join(' ')
      remote_exec(command)
    end

    private def fail_with(message : String) : PluginResult
      PluginResult.new(changed: false, failed: true, msg: message)
    end

    # Real's action plugin removes its per-task tmp dir in a `finally`, so
    # the transferred patch file is gone whether or not the module ran.
    private def cleanup_staged_src : Nil
      staged = @params["__cleanup_after_patch_src"]?.presence
      return unless staged
      File.delete(staged) if File.exists?(staged)
    rescue
      # Best-effort, like the action's own cleanup.
    end
  end
end

input = STDIN.gets_to_end
config = JSON.parse(input)
plugin = Krikri::PatchPlugin.new(config)
plugin.run
