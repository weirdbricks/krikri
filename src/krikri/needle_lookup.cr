require "system/user"

module Krikri
  # Ansible's controller-side relative-src lookup (`ActionBase
  # ._find_needle` -> `DataLoader.path_dwim_relative_stack`): the ordered
  # candidate list a missing file's "Could not find or access" error
  # reports, and the same list resolution searches. Behavior matched to
  # ansible-core's dataloader.py, live-verified against ansible-playbook
  # for template:/copy:/script:/unarchive: with a missing relative src
  # (playbook-dir task and in-role task):
  #
  #   for each path in the task's search stack:
  #     <path>/<dirname>/<src>      (only when src's first path component
  #                                 is not <dirname> itself - `copy: src=
  #                                 files/x` searches <role>/files/x, never
  #                                 <role>/files/files/x)
  #     <path>/<src>
  #   then the loader basedir as last resort:
  #     <basedir>/<dirname>/<src>   (same dirname-skip condition)
  #     <basedir>/<src>
  #
  # A leading `/` or `~` takes path_dwim_relative_stack's absolute branch:
  # unfrackpath expands the ~ and normalizes for the existence check and
  # builds no candidate list. unarchive's action plugin is the one that
  # additionally calls os.path.expanduser on src BEFORE _find_needle
  # (unarchive.py:75), so its miss reports the expanded absolute path;
  # every other action reports the literal source it handed the loader
  # (a leading `~` stays `~` in the error text).
  #
  # The message shape comes from AnsibleFileNotFound.__init__: with a
  # non-empty path list the " on the Ansible Controller." tail lands
  # after the LAST searched path (no list at all for an absolute src,
  # whose lookup never populates one). Since 2.21 the "If you are using
  # a module ... remote_src option" sentence is the exception's help
  # text (_default_help_text), not part of the raised message - the
  # message ends at " on the Ansible Controller." in the fatal result,
  # and for script:/template: the console caused-by segment carries no
  # hint at all (live-verified vs 2.21.6).
  module NeedleLookup
    # What one controller-side src lookup searched and resolved: the
    # source it reports (unarchive's expanduser'd value, everyone else's
    # original spelling), the existing path (if any) and the Searched-in
    # candidate list for a miss.
    struct Lookup
      getter src : String
      getter resolved : String?
      getter candidates : Array(String)

      def initialize(@src : String, @resolved : String?, @candidates : Array(String))
      end
    end

    # Python os.path.expanduser: HOME wins for bare ~ (with the passwd
    # entry only when HOME is unset), ~user reads the passwd entry, and an
    # unknown user or empty home leaves the path untouched. Ansible's
    # unarchive action runs this on a controller-side src before its
    # _find_needle lookup (live-verified vs 2.21.6, issue #3074).
    def self.expand_user(path : String) : String
      return path unless path.starts_with?('~')

      slash = path.index('/', 1)
      index = slash || path.size
      home = if index == 1
               if configured = ENV["HOME"]?
                 configured
               else
                 System::User.find_by?(id: LibC.getuid.to_s).try(&.home_directory)
               end
             else
               System::User.find_by?(name: path[1...index]).try(&.home_directory)
             end
      return path unless home && !home.empty?

      home + path[index..]
    end

    # ActionBase._remote_expand_user: the `~` expansion ansible's ACTION
    # plugins apply to the paths they gate on themselves (unarchive's
    # dest:/creates:, copy's dest, fetch's src, ...). It deliberately
    # ignores $HOME - ShellBase.expand_user builds `echo ~<remote_user>`
    # ("We just ignore $HOME"), so a bare `~` resolves the TARGET's
    # passwd entry of the remote user (the become user under become; the
    # plugin process runs as that very user here), `~user` reads that
    # user's entry, and an unknown user stays literal (what
    # `echo ~nosuch` prints). Only an empty remote user (a failed
    # getpass) leaves real sending bare `echo ~`, which the shell
    # resolves against HOME - the one HOME fallback below.
    #
    # Not the same as .expand_user above (os.path.expanduser semantics,
    # HOME first): the two answer different real code paths, and with
    # HOME pointing somewhere other than the passwd home they disagree -
    # verified vs 2.21.6 in the #3106 matrix, where `dest: "~/x"` failed
    # with "dest '<passwd home>/x' must be an existing dir" (the action
    # gate) while the module's own message named "<HOME>/x".
    def self.expand_remote_user(path : String) : String
      return path unless path.starts_with?('~')

      slash = path.index('/', 1)
      index = slash || path.size
      home = if index == 1
               entry = System::User.find_by?(id: LibC.getuid.to_s).try(&.home_directory)
               (entry && !entry.empty?) ? entry : ENV["HOME"]?
             else
               System::User.find_by?(name: path[1...index]).try(&.home_directory)
             end
      return path unless home && !home.empty?

      home + path[index..]
    end

    # path_dwim_relative_stack's absolute branch checks existence with
    # unfrackpath(source, follow=False): expanduser + normpath, never
    # resolving symlinks. The reported source stays *src* unless the
    # caller already expanded it (see #resolve's expand_user flag).
    private def self.unfrack_path(path : String) : String
      File.expand_path(expand_user(path))
    end

    # One controller-side _find_needle search. *expand_user* mirrors
    # unarchive's action plugin calling os.path.expanduser before the
    # lookup; *cwd_fallback* keeps the old last-resort relative-to-cwd
    # resolution script:/patch:/unarchive: had beyond Ansible's list.
    def self.resolve(stack : Array(String), basedir : String, dirname : String, src : String, expand_user : Bool = false, cwd_fallback : Bool = false) : Lookup
      lookup_src = expand_user ? expand_user(src) : src
      if lookup_src.starts_with?('/') || lookup_src.starts_with?('~')
        test_path = unfrack_path(lookup_src)
        resolved = File.exists?(test_path) ? test_path : nil
        return Lookup.new(lookup_src, resolved, [] of String)
      end

      candidate_paths = candidates(stack, File.expand_path(basedir), dirname, lookup_src)
      resolved = candidate_paths.find { |candidate| File.exists?(candidate) }
      if resolved.nil? && cwd_fallback
        cwd_path = File.expand_path(lookup_src)
        resolved = cwd_path if File.exists?(cwd_path)
      end
      Lookup.new(lookup_src, resolved, candidate_paths)
    end

    # The task's search stack: Ansible's `Task.get_search_path()` - the
    # role dependency chain, current role first, then the directory of
    # the file the task lives in (deduplicated against the role paths).
    # The basedir is NOT part of this - path_dwim_relative_stack appends
    # it unconditionally in #candidates.
    def self.search_stack(role_path : String?, role_parent_paths : Array(String)?, task_file_dir : String?) : Array(String)
      stack = [] of String
      stack << File.expand_path(role_path) if role_path
      # role_parent_paths is root-first (outermost .. parent); Ansible's
      # reversed dep chain runs current-role first.
      role_parent_paths.try(&.reverse.each { |path| stack << File.expand_path(path) })
      if task_file_dir
        dir = File.expand_path(task_file_dir)
        stack << dir unless stack.includes?(dir)
      end
      stack
    end

    def self.candidates(stack : Array(String), basedir : String, dirname : String, src : String) : Array(String)
      search = [] of String
      # path_dwim_relative_stack compares src's first path component
      # against dirname and skips the <dirname>/<src> form when they
      # match, so a src that already carries its subdir prefix cannot
      # produce <role>/files/files/<src> candidates (#1197).
      add_dirname = src.split('/')[0] != dirname
      stack.each do |path|
        upath = File.expand_path(path)
        role_base = File.dirname(upath)
        # Ansible's in-role branch: the search path points at a role's
        # tasks/ directory - look in the role root's dirname/ dir and
        # the tasks dir itself before the generic candidates
        if role_base.ends_with?("/tasks") && role_path?(upath)
          search << File.join(File.dirname(role_base), dirname, src)
          search << File.join(role_base, src)
        end
        search << File.join(upath, dirname, src) if add_dirname
        search << File.join(upath, src)
      end
      search << File.join(basedir, dirname, src) if add_dirname
      search << File.join(basedir, src)
      search
    end

    # The not-found text without its trailing period: static imports and
    # include_tasks chain the DataLoader's OSError onto this same sentence
    # with a colon, and every emitter builds its wording through here so
    # the head, Searched-in list and Controller tail cannot drift.
    # `falsy_name` picks AnsibleFileNotFound's other head: only a TRUTHY
    # lookup name renders "Could not find or access '<X>'" - a falsy one
    # (None, [], {} ...) falls back to the bare "Could not find file"
    # while the Searched-in list stays the same (live-verified vs 2.19.11,
    # issue #850; an include_vars: lookup can carry such a value).
    def self.not_found_clause(src : String, candidates : Array(String), falsy_name : Bool = false) : String
      head = falsy_name ? "Could not find file" : "Could not find or access '#{src}'"
      if candidates.empty?
        "#{head} on the Ansible Controller"
      else
        "#{head}\nSearched in:\n\t#{candidates.join("\n\t")} on the Ansible Controller"
      end
    end

    def self.not_found_message(src : String, candidates : Array(String), falsy_name : Bool = false) : String
      "#{not_found_clause(src, candidates, falsy_name)}."
    end

    def self.not_found_message_prefix?(msg : String) : Bool
      msg.starts_with?("Could not find or access '")
    end

    def self.not_found_message?(msg : String) : Bool
      not_found_message_prefix?(msg) && msg.ends_with?(" on the Ansible Controller.")
    end

    def self.task_failed_not_found_prefix?(msg : String) : Bool
      msg.starts_with?("Task failed: ") && not_found_message_prefix?(msg["Task failed: ".size..])
    end

    # The not-found text inside a "Task failed: " wrapper whose inner
    # message carries the full Controller tail (unarchive's action-level
    # miss); uri's pre-2.21 spelling appends the remote_src hint inside
    # msg and deliberately returns nil here.
    def self.task_failed_not_found_inner(msg : String) : String?
      return nil unless task_failed_not_found_prefix?(msg)
      inner = msg["Task failed: ".size..]
      not_found_message?(inner) ? inner : nil
    end

    # copy's action plugin re-raises the loader's AnsibleFileNotFound as an
    # empty-message AnsibleActionFail (`raise AnsibleActionFail(result=result)
    # from ex`), and the executor renders that empty message as this prefix in
    # front of the not-found text. It holds on EVERY connection type (local
    # and ssh both live-verified against 2.19.11): copy's action-level fail is
    # re-raised through the controller rather than collapsed into a
    # "Task failed: " wrapper, unlike script/unarchive. The emitter (the
    # executor's copy src-miss result) and the consumers (the display's
    # caused-by chain and its no_log block gate) all go through this module so
    # the wording and the shape tests cannot drift apart.
    ACTION_FAIL_PREFIX = "Unexpected AnsibleActionFail error: "

    def self.action_fail_message(src : String, candidates : Array(String)) : String
      ACTION_FAIL_PREFIX + not_found_message(src, candidates)
    end

    # The not-found text inside copy's ACTION_FAIL_PREFIX wrapper when *msg*
    # is copy's action-level src miss, nil for every other not-found wording
    # (script/unarchive/template keep their own prefix, and a uri src miss
    # carries "Task failed: ").
    def self.action_fail_not_found(msg : String) : String?
      return nil unless msg.starts_with?(ACTION_FAIL_PREFIX)
      inner = msg[ACTION_FAIL_PREFIX.size..]
      not_found_message?(inner) ? inner : nil
    end

    # Matches DataLoader._is_role's shape: a directory that looks like a
    # role because it (or its parent) holds a main.yml/meta/tasks entry.
    def self.role_path?(path : String) : Bool
      untasked = ["main.yml", "main.yaml", "main"].any? { |entry| File.file?(File.join(path, entry)) }
      tasked = ["tasks/main.yml", "tasks/main.yaml", "tasks/main", "meta/main.yml", "meta/main.yaml", "meta/main"].any? do |entry|
        File.file?(File.join(path, entry)) || File.file?(File.join(File.dirname(path), entry))
      end
      (path.matches?(/\/tasks\//) && untasked) || tasked
    end
  end
end
