require "../playbook_parser"

module Krikri
  class PlaybookParser
    # The fiber the CLI itself runs on: it is the only fiber whose
    # statically-imported notices are ever drained and printed (the CLI
    # parses on this fiber and drains once, after the load, at -vv; a
    # notice recorded by a run-time include_tasks/include_role parse on a
    # worker fiber is never printed today), so an outermost scope ending
    # on any other fiber discards its notices with its collector instead
    # of leaking a fiber-keyed entry for the rest of the run.
    @@main_fiber = Fiber.current

    # One parse run's warning state (issue #3288): per-fiber collector (concurrent
    # parses never share buffers); dedup sets are per-RUN, process-wide under one
    # mutex, FIFO-bounded.
    class WarningCollector
      RESERVED_DEDUP_LIMIT = 4096

      property buffers = [] of String
      property notices = [] of String

      # Dedup insertion under the shared mutex: true when *text* was new.
      # The sets stay bounded by evicting the oldest entries (insertion
      # order, Set#first) past the limit; a re-printed warning long after
      # eviction is the accepted trade against unbounded growth. An
      # optional *guard* runs under the same lock, only for a text the
      # store has never seen, so a caller can fold its own per-scope
      # check (and marking) into the same atomic step.
      def self.dedup_add?(store : Set(String), mutex : Mutex, text : String, guard : Proc(Bool)? = nil) : Bool
        mutex.synchronize do
          return false if store.includes?(text)
          return false if guard && !guard.call
          store << text
          while store.size > RESERVED_DEDUP_LIMIT
            store.delete(store.first)
          end
          true
        end
      end
    end

    @@warning_dedup_mutex = Mutex.new
    @@warning_dedup_immediate = Set(String).new
    @@warning_dedup_tags = Set(String).new
    @@warning_dedup_toplevel = Set(String).new
    @@warning_collectors = {} of Fiber => WarningCollector

    # The current fiber's collector, created on first use. Callers that
    # only ever run inside a collecting scope reuse that scope's frame;
    # runtime includes (parse_tasks outside any outer parse) create a
    # fresh one for their own scope.
    def self.warning_collector : WarningCollector
      @@warning_collectors[Fiber.current] ||= WarningCollector.new
    end

    # The current fiber's collector if one exists, without creating one:
    # reads outside any scope must not leave an entry behind.
    def self.current_warning_collector : WarningCollector?
      @@warning_collectors[Fiber.current]?
    end

    # Drops the current fiber's collector once its outermost scope has
    # ended (buffers empty), discarding any notices it still holds -
    # except on the CLI fiber, whose notices the CLI is still going to
    # drain and print. So a finished worker-fiber parse leaves nothing
    # behind for the next parse on that fiber, and the fiber-keyed map
    # does not itself grow one entry per fiber forever.
    private def self.release_warning_collector_if_idle : Nil
      collector = @@warning_collectors[Fiber.current]?
      return unless collector
      return unless collector.buffers.empty?
      return if !collector.notices.empty? && Fiber.current == @@main_fiber
      @@warning_collectors.delete(Fiber.current)
    end

    # Ansible's load_list_of_blocks displays "statically imported:
    # <path>" (display.vv, so -vv and above) once per import_tasks: file
    # it loads, in load order, before descending into the file's own
    # nested imports. The parser records one notice per successful static
    # import; the CLI drains and prints them at -vv alongside the rest of
    # Ansible's startup banner output.
    def self.record_static_import(path : String) : Nil
      warning_collector.notices << "statically imported: #{path}"
    end

    def self.drain_static_import_notices : Array(String)
      collector = current_warning_collector
      return [] of String unless collector
      notices = collector.notices.dup
      collector.notices.clear
      release_warning_collector_if_idle
      notices
    end

    # Bound check for the tests (issue #3288): live fiber-keyed collectors.
    def self.warning_collector_count : Int32
      @@warning_collectors.size
    end

    # Bound check for the tests (issue #3288): total dedup entries kept.
    def self.reserved_dedup_size : Int32
      @@warning_dedup_mutex.synchronize do
        @@warning_dedup_immediate.size + @@warning_dedup_tags.size + @@warning_dedup_toplevel.size
      end
    end

    # ansible-core's reserved variable names (the Ansible module's
    # get_reserved_names, live-verified from 2.21.6's own list - the
    # `with_` PREFIX entry excluded: a vars: entry named `with_items`
    # does not warn, every exact name does; 2.21 added
    # `validate_argspec`). A play/task `vars:` entry with one of these
    # names emits "[WARNING]: Found variable using reserved name 'X'."
    # with an Origin block naming the var key's own position -
    # live-verified byte-for-byte vs 2.21.6 (play vars and task vars
    # both warn, at definition/compile time; the `validate_argspec`
    # shape was captured with bin/krikri-capture-case in case
    # 3620-reserved-validate-argspec). `vars` itself is NOT in the list:
    # ansible's warn_if_reserved does `varnames.discard('vars')` (it is
    # added internally, so safe to ignore), so a `vars:` key never warns
    # there - a top-level `vars:` in a role's vars/main.yml must stay
    # silent too.
    RESERVED_VAR_NAMES = %w[
      action always any_errors_fatal args async async_val become become_exe
      become_flags become_method become_user block changed_when check_mode
      collections connection cycler debugger delay delegate_facts delegate_to
      dict diff environment fact_path failed_when force_handlers gather_facts
      gather_timeout handlers hosts ignore_errors ignore_unreachable joiner
      lipsum local_action lookup loop loop_control loop_with
      max_fail_percentage module_defaults name namespace no_log notify now
      omit order poll port post_tasks pre_tasks q query range register
      remote_user rescue retries roles run_once serial strategy tags tasks
      throttle timeout undef until validate_argspec vars_files vars_prompt when
    ]

    private def self.play_start_line(source_map : YamlSourceMap?, index : Int32) : Int32
      source_map.try(&.at?(index.to_s)).try(&.[0]) || 1
    end

    record SourceLines, mtime : Time, size : Int64, lines : Array(String)
    @@source_lines = Hash(String, SourceLines).new
    SOURCE_LINES_MUTEX = Mutex.new

    # Cached per file, validated by mtime and size so a tasks file rewritten
    # mid-run (a template: that generates one before an include_tasks:) is
    # re-read; the mutex covers the runtime include_tasks parse path, which
    # can run inside concurrent per-host fibers.
    private def self.source_lines(path : String) : Array(String)?
      info = File.info(path) rescue return nil
      SOURCE_LINES_MUTEX.synchronize do
        cached = @@source_lines[path]?
        return cached.lines if cached && cached.mtime == info.modification_time && cached.size == info.size
        lines = File.read_lines(path) rescue return nil
        @@source_lines[path] = SourceLines.new(info.modification_time, info.size, lines)
        lines
      end
    end

    # The same cached lines the excerpt code reads, through source_lines.
    # A file that is missing or unreadable is re-read so the caller gets
    # the same exception it always did (issue #3287).
    private def self.source_lines_or_raise(path : String) : Array(String)
      source_lines(path) || File.read_lines(path)
    end

    # One source line (1-based) via the mtime-validated cache, nil when
    # the line is past EOF - replacing source_line_at(path, line)
    # at every excerpt site (issue #3287).
    private def self.source_line_at(path : String, line : Int32) : String?
      source_lines(path).try(&.[line - 1]?)
    end

    # Real 2.19.11 (live-verified) warns at LOAD for every mapping-form legacy
    # action:/local_action:, Origin at the mapping's first key, directive as
    # written. Deduped per origin; no position omits only the Origin block.
    @@action_mapping_deprecations = Set(String).new
    ACTION_DEPRECATION_MUTEX = Mutex.new

    # The hand-rolled Origin excerpt both mapping-action deprecation
    # warnings printed (issue #3285): "Origin: <abs>:<line>:<col>", a
    # blank line, up to two preceding lines plus the target line
    # (120-col truncation), the caret line, and a trailing blank line.
    # Returns "" when the position cannot be shown, matching the old
    # inline guards exactly.
    private def self.deprecation_origin_excerpt(source_file : String?, lines : Array(String)?, pos : YamlSourceMap::Pos?) : String
      return "" unless source_file && pos && (ls = lines)
      line = pos[0]
      return "" unless line > 0
      col = pos[1]
      return "Origin: #{File.expand_path(source_file)}\n\n" if ErrorBlock.positionless_source?(source_file)
      String.build do |io|
        io << "Origin: " << File.expand_path(source_file) << ":" << line << ":" << col << "\n"
        io << "\n"
        label_width = line.to_s.size
        max_src_line_len = 120 - label_width - 1
        start_idx = Math.max(0, (line - 1) - 2)
        (start_idx..(line - 1)).each do |idx|
          src = ls[idx].chomp.gsub('\t', ' ')
          src = src.size > max_src_line_len ? src[0...max_src_line_len - 3] + "..." : src
          io << (idx + 1).to_s.rjust(label_width) << (src.empty? ? "" : " ") << src << "\n"
        end
        io << " " * label_width << " " << " " * (col - 1) << "^ column " << col << "\n"
        io << "\n"
      end
    end

    private def self.warn_action_mapping_deprecation(source_file : String?, source_map : YamlSourceMap?, prefix : String, directive_key : String) : Nil
      # DEPRECATION_WARNINGS off silences load-time deprecations too
      # (Display.deprecated drives every one of them).
      return unless Krikri::DeprecationHint.enabled?
      text = String.build do |io|
        io << "[DEPRECATION WARNING]: Using a mapping for `action` is deprecated. This feature will be removed from ansible-core version 2.23.\n"
        pos = source_map.try(&.at?("#{prefix}/#{directive_key}"))
        io << deprecation_origin_excerpt(source_file, source_file.try { |path| File.file?(path) ? source_lines(path) : nil }, pos)
        io << "Use a string value for `action`.\n"
        io << "\n"
      end
      # The runtime include_tasks parse path runs inside concurrent
      # per-host fibers, so the dedup set needs the same mutex treatment
      # as the source-line cache above.
      ACTION_DEPRECATION_MUTEX.synchronize do
        return if @@action_mapping_deprecations.includes?(text)
        @@action_mapping_deprecations << text
        Krikri::DeprecationHint.print_hint_once
      end
      STDERR.puts text
    end

    # Legacy k=v merge deprecation (mod_args, live-verified vs 2.19.11, #792):
    # free-form string module beside any args: warns at load; keys are parse_kv's
    # minus _raw_params (command family: only the 8 specials). Origin at the
    # value token. action: directives never warn. Deduped by full text.
    @@legacy_kv_merge_deprecations = Set(String).new
    LEGACY_KV_MERGE_DEPRECATION_MUTEX = Mutex.new

    private def self.warn_legacy_kv_args_deprecation(source_file : String?, source_map : YamlSourceMap?, prefix : String, module_name : String, module_params : YAML::Any?, has_args_keyword : Bool) : Nil
      return unless has_args_keyword
      return unless (mp = module_params) && (s = mp.as_s?)

      # The k=v keys real's parse_kv would keep, rebuilt from the same
      # primitives parse_inline_kv_params uses (its stripped-key result
      # cannot express parse_kv's check on the UNSTRIPPED key text:
      # `chdir =/x` tokenizes as separate `chdir`/`=` tokens and never
      # becomes a key, and the pos>0 floor rejects a token that is only
      # `=`). Escaped `\=` tokens keep raw_params status (no key), the
      # same escaped-equals fallback parse_kv applies.
      keys = Array(String).new
      split_shell_like(strip_line_continuation_tokens(s)).each do |token, _|
        decoded = decode_kv_escapes(token)
        eq = find_unescaped_kv_separator(decoded)
        next if eq.nil?
        raw_key = decoded[0, eq]
        # check_raw=True (the free-form command family) only promotes
        # the command specials to options; every other token stays
        # command text and never names a key.
        next if RAW_COMMAND_MODULES.includes?(module_name) && !PARSE_KV_COMMAND_SPECIALS.includes?(raw_key)
        keys << raw_key.strip
      end
      return if keys.empty?
      # Duplicates collapse like parse_kv's options dict (last value
      # wins, one key in the set) before the sorted repr join.
      kv_args = keys.uniq.sort!.map { |key| "'#{key}'" }.join(", ")

      # Same DEPRECATION_WARNINGS gate as warn_action_mapping_deprecation.
      return unless Krikri::DeprecationHint.enabled?
      text = String.build do |io|
        io << "[DEPRECATION WARNING]: Merging legacy k=v args (" << kv_args << ") into task args. This feature will be removed from ansible-core version 2.23.\n"
        pos = source_map.try(&.at?(prefix))
        io << deprecation_origin_excerpt(source_file, source_file.try { |path| File.file?(path) ? source_lines(path) : nil }, pos)
        io << "Include all task args in the task `args` mapping.\n"
        io << "\n"
      end
      # The runtime include_tasks parse path runs inside concurrent
      # per-host fibers, so the dedup set needs the same mutex treatment
      # as the action-mapping one above.
      LEGACY_KV_MERGE_DEPRECATION_MUTEX.synchronize do
        return if @@legacy_kv_merge_deprecations.includes?(text)
        @@legacy_kv_merge_deprecations << text
        Krikri::DeprecationHint.print_hint_once
      end
      STDERR.puts text
    end

    # The single output path for every reserved-name / reserved-tagname
    # warning printed at load or at a run-time vars-apply point: one
    # STDERR.print of the fully rendered block, outside every collector
    # and dedup lock. Task deferral is NOT an output path: a task's
    # parked text is handed to the executor untouched and the executor
    # prints it (see Task#pending_reserved_warning) - this method is
    # only for text that is printed now.
    def self.print_reserved_warning(text : String) : Nil
      STDERR.print text
    end

    # ansible-core emits the reserved-name warning from
    # VariableManager.get_vars, i.e. only once a task actually executes -
    # a load refused before the first task (e.g. a removed bare `include:`)
    # shows no reserved-name warning (live-verified vs 2.19.11, issue
    # #634). While a load is in flight its warnings are buffered per
    # scope: a successful load flushes them (nested loads append into the
    # enclosing scope), a refused load discards them.
    def self.collecting_reserved_warnings(&)
      # The parse memo (ParseMemo) spans the same scope as the warning
      # collector: nested parses on this fiber share it, and the
      # outermost one drops it however it ends (issue #3287).
      memo = (@@parse_memos[Fiber.current] ||= ParseMemo.new)
      memo.depth += 1
      begin
        collecting_reserved_warnings_inner { yield }
      ensure
        memo.depth -= 1
        @@parse_memos.delete(Fiber.current) if memo.depth == 0
      end
    end

    private def self.collecting_reserved_warnings_inner(&)
      collector = warning_collector
      collector.buffers.push("")
      begin
        result = yield
      rescue ex
        collector.buffers.pop
        # A refused outermost parse never reaches the CLI drain, so its
        # notices would leak into the next parse on this fiber: discard
        # them with the scope. A refused NESTED parse keeps the outer
        # scope's notices (its caller may yet succeed and drain them).
        collector.notices.clear if collector.buffers.empty?
        release_warning_collector_if_idle
        raise ex
      end
      text = collector.buffers.pop
      if collector.buffers.empty?
        print_reserved_warning(text) unless text.empty?
      else
        collector.buffers[-1] += text
      end
      release_warning_collector_if_idle
      result
    end

    # ansible's load_list_of_tasks calls VariableManager.get_vars for every
    # include_tasks:/import_tasks:/import_role: statement while it is being
    # loaded (helpers.py), so that statement's reserved-name vars warn
    # before the play starts - and still warn when an earlier failure means
    # it is never reached (live-verified vs 2.21.6, issue #1594). These are
    # not buffered: a load a later task refuses still prints the warnings
    # load_list_of_tasks already emitted. Deduped on the whole rendered
    # block, like Display's own warning dedupe, for a role the loader parses
    # more than once. include_role: is absent on purpose - real only calls
    # get_vars for it when the statement runs, not at load.
    private def self.warn_reserved_vars(keys : Array(String), source_file : String?, from_line : Int32, task : Task? = nil, immediate : Bool = false) : Nil
      return unless sf = source_file
      # Runs once per parsed task: the key check comes before any
      # filesystem work, so tasks without a reserved-name var (the
      # overwhelming majority) never touch the playbook file.
      return unless keys.any? { |key| RESERVED_VAR_NAMES.includes?(key) }
      return unless File.file?(sf)
      lines = source_lines(sf) || return
      keys.each do |key|
        next unless RESERVED_VAR_NAMES.includes?(key)
        found = locate_reserved_key(lines, key, from_line)
        next unless found
        emit_reserved_warning(key, sf, lines, found, task, immediate)
      end
    end

    # Shared emit for every task-parse-path reserved-name warning: the
    # Origin block already ends in a newline, so one more gives the blank
    # line ansible prints after it.
    private def self.emit_reserved_warning(key : String, source_file : String, lines : Array(String), found : Tuple(Int32, Int32), task : Task? = nil, immediate : Bool = false) : Nil
      text = "[WARNING]: Found variable using reserved name '#{key}'.\n" \
             "#{reserved_origin_block(source_file, lines, found[0], found[1])}\n"
      # A task-level scan defers onto the Task object instead: ansible
      # only reaches VariableManager.get_vars when the task actually
      # runs, so a play aborted before it must stay silent (issue #473).
      if task
        task.pending_reserved_warning = "#{task.pending_reserved_warning}#{text}"
        return
      end
      if immediate
        return unless WarningCollector.dedup_add?(@@warning_dedup_immediate, @@warning_dedup_mutex, text)
        print_reserved_warning(text)
        return
      end
      buffers = current_warning_collector.try(&.buffers)
      if buffers.nil? || buffers.empty?
        print_reserved_warning(text)
      else
        buffers[-1] += text
      end
    end

    # The tag words ansible-core treats as reserved (Taggable._RESERVED);
    # every parsed object carrying one in its `tags:` warns.
    RESERVED_TAG_NAMES = {"tagged", "all", "untagged"}

    # ansible-core's Taggable._load_tags warns whenever the tags it just
    # loaded name a reserved word. The Origin points at the tags VALUE
    # node, not the key: the opening bracket of a flow list, the first
    # item's line for a block list, the scalar itself otherwise
    # (live-verified vs 2.21.6). A scalar is comma-split first, exactly
    # as _load_tags splits it, so `tags: "all, foo"` warns for 'all'.
    # When two or more reserved words appear, real's own list comes from
    # a Python set (process-randomized order), so document order is used
    # here instead - the only order that stays reproducible.
    # *prefix* is the tags VALUE node's source-map path.
    def self.warn_reserved_tagnames(tags_yaml : YAML::Any, source_file : String?, source_map : YamlSourceMap?, prefix : String) : Nil
      return unless sf = source_file
      return unless source_map && File.file?(sf)

      names = if list = tags_yaml.as_a?
                list.map { |entry| safe_yaml_to_string(entry) }
              else
                safe_yaml_to_string(tags_yaml).split(',').map(&.strip)
              end
      pos = source_map.at?(prefix) || return
      emit_reserved_tagnames(names, sf, pos)
    end

    # The already-flattened form, for tags whose value was located earlier:
    # an include-family `apply: {tags:}` mapping is loaded by real only
    # when the include actually runs (its implicit apply-Block is built at
    # execution time), so its warning prints then, not at playbook load.
    def self.emit_reserved_tagnames(tags : Array(Tag), source_file : String?, pos : {Int32, Int32}?) : Nil
      emit_reserved_tagnames(tags.compact_map(&.string_value), source_file, pos)
    end

    def self.emit_reserved_tagnames(tags : Array(String), source_file : String?, pos : {Int32, Int32}?) : Nil
      return unless sf = source_file
      return unless pos && File.file?(sf)

      found = tags.uniq.select { |tag| RESERVED_TAG_NAMES.includes?(tag) }
      return if found.empty?

      text = "[WARNING]: Found reserved tagnames in tags: [#{found.map { |tag| "'#{tag}'" }.join(", ")}], we do not recommend doing this as it might give unexpected results\n" \
             "#{ErrorBlock.origin_context(File.expand_path(sf), pos[0], pos[1])}\n\n"
      # Display's own warning dedupe keys on the whole formatted block, so
      # the same tags position parsed twice (a role loaded again at run
      # time by an include_role:) prints once.
      return unless WarningCollector.dedup_add?(@@warning_dedup_tags, @@warning_dedup_mutex, text)
      print_reserved_warning(text)
    end

    # ansible-core 2.19 warns for a task's `register:` name too (issue
    # #469) - same text, Origin pointing at the register VALUE token.
    private def self.warn_reserved_register(register : String?, source_file : String?, from_line : Int32, task : Task? = nil) : Nil
      return unless register && RESERVED_VAR_NAMES.includes?(register)
      return unless sf = source_file
      return unless File.file?(sf)
      lines = source_lines(sf) || return
      found = locate_reserved_register(lines, from_line)
      return unless found
      emit_reserved_warning(register, sf, lines, found, task)
    end

    # A reserved-key scan stops at the next task/section entry ("- " at
    # column 0-ish) so a later, unrelated same-named key never steals the
    # position.
    private def self.task_entry_boundary?(line : String, idx : Int32, from_line : Int32) : Bool
      idx > (from_line - 1) && !line.strip.empty? &&
        line.strip.starts_with?("- ") && line.size - line.lstrip.size < 4
    end

    private def self.locate_reserved_register(lines : Array(String), from_line : Int32) : Tuple(Int32, Int32)?
      ((from_line - 1)...lines.size).each do |idx|
        line = lines[idx]
        break if task_entry_boundary?(line, idx, from_line)
        if m = line.match(/^(\s*)register:(\s*)(\S)/)
          return {idx, m[1].size + "register:".size + m[2].size + 1}
        end
      end
      nil
    end

    # The var key's own line: the first `key:` after *from_line* (1-based),
    # stopping at the next task/section entry ("- " at column 0-ish) so a
    # later, unrelated same-named var never steals the position.
    private def self.locate_reserved_key(lines : Array(String), key : String, from_line : Int32) : Tuple(Int32, Int32)?
      needle = if (memo = parse_memo) && (known = memo.reserved_key_regexes[key]?)
                 known
               else
                 built = /^(\s*)#{Regex.escape(key)}:\s*(\S|$)/
                 memo.reserved_key_regexes[key] = built if memo
                 built
               end
      # A same-named module/task key (`include_role: name: x`) precedes the
      # `vars:` entry; ansible's Origin points at the vars entry, so the
      # scan starts at the task's `vars:` line when there is one.
      start = from_line - 1
      ((from_line - 1)...lines.size).each do |idx|
        line = lines[idx]
        break if task_entry_boundary?(line, idx, from_line)
        if line =~ /^\s*(- )?vars:\s*$/
          start = idx + 1
          break
        end
      end
      (start...lines.size).each do |idx|
        line = lines[idx]
        break if task_entry_boundary?(line, idx, from_line)
        if (m = line.match(needle)) && (line.size - line.lstrip.size) >= 4
          return {idx, m[1].size + 1}
        end
      end
      nil
    end

    # Top-level (column-1) variant for role defaults/vars files: a role
    # vars file's keys sit at indent 0, so locate_reserved_key's
    # indent >= 4 requirement never matches them - and the Origin column
    # is simply indent + 1 = 1. First `key:` at column 1 wins, matching
    # the top-level mapping the vars loader actually reads.
    private def self.locate_reserved_toplevel_key(lines : Array(String), key : String) : Tuple(Int32, Int32)?
      needle = if (memo = parse_memo) && (known = memo.reserved_toplevel_regexes[key]?)
                 known
               else
                 built = /^(#{Regex.escape(key)}):\s*(\S|$)/
                 memo.reserved_toplevel_regexes[key] = built if memo
                 built
               end
      lines.each_with_index do |line, idx|
        return {idx, 1} if line.match(needle)
      end
      nil
    end

    # Reserved-name warnings for top-level keys of role vars files, at role LOAD
    # (live-verified vs 2.19.11; before the PLAY banner for play roles). Deduped
    # per file+key, and per role load only from the first file defining the key
    # (issue #397 earliest Origin wins). Public: RoleLoader owns the parse.
    def self.warn_reserved_toplevel_vars(path : String, keys : Array(String), role_warned : Set(String)? = nil) : Nil
      return unless keys.any? { |key| RESERVED_VAR_NAMES.includes?(key) }
      return unless File.file?(path)
      lines = source_lines(path) || return
      keys.each do |key|
        next unless RESERVED_VAR_NAMES.includes?(key)
        found = locate_reserved_toplevel_key(lines, key)
        next unless found
        dedup_key = File.expand_path(path) + ":" + key
        guard = -> {
          if role_warned.try(&.includes?(key))
            false
          else
            role_warned.try(&.<< key)
            true
          end
        }
        next unless WarningCollector.dedup_add?(@@warning_dedup_toplevel, @@warning_dedup_mutex, dedup_key, guard)
        print_reserved_warning("[WARNING]: Found variable using reserved name '#{key}'.\n" \
                               "#{reserved_origin_block(path, lines, found[0], found[1])}\n")
      end
    end

    # Ansible's vars manager reads a whole vars_files entry while
    # finalizing the play, BEFORE any PLAY output. An entry it cannot read
    # as a file (a directory, an unreadable path) is an AnsibleParserError
    # with no Origin block - parser-error rc=4, refusing the whole run
    # (see VarsFilesUnreadableError) - and a vault-armored one no supplied
    # secret can open refuses it too (rc=1, "Invalid vars_files file
    # '<path>': ...") rather than leaving every name it defines undefined,
    # which is what silently parsing the ciphertext as a YAML string used
    # to do (issue #1462). A fact-templated path cannot be resolved here;
    # TaskExecutor's runtime loader raises the vault error for it.
    def self.check_vars_file_load(path : String) : Nil
      text = begin
        File.read(path)
      rescue ex : IO::Error
        raise VarsFilesUnreadableError.new(path, ex)
      end
      plaintext = if Vault.encrypted?(text)
                    begin
                      Vault.maybe_decrypt(text)
                    rescue ex : Vault::Error
                      raise VarsFilesVaultError.new(path, Vault.decrypt_failure_message(ex))
                    end
                  else
                    text
                  end
      check_vars_file_contents(path, plaintext)
      nil
    end

    # ansible-core's vars manager validates a vars_files entry's shape
    # while finalizing the play: a mapping, or a list whose EVERY item
    # is a mapping (an empty/null document is an empty mapping).
    # Anything else refuses the run with InvalidVarsFileError. The
    # runtime loader (TaskExecutor#load_vars_files) applies the same
    # check to paths it resolves per host.
    def self.check_vars_file_contents(path : String, text : String) : Nil
      parsed = begin
        YAML.parse(text)
      rescue ex : YAML::ParseException
        raise YamlSyntaxError.new(path, text, ex)
      end
      check_vars_file_node(path, parsed, text)
      nil
    end

    # The shape check proper, over an already-parsed document. A list
    # item that is not a mapping refuses at THAT item's position.
    def self.check_vars_file_node(path : String, node : YAML::Any, text : String) : Nil
      raw = node.raw
      return if raw.nil? || raw.is_a?(Hash)
      if items = node.as_a?
        return if items.all? { |item| item.raw.nil? || item.raw.is_a?(Hash) }
        bad_index = items.index { |item| !(item.raw.nil? || item.raw.is_a?(Hash)) }
        return if bad_index.nil?
        bad = items[bad_index]
        raise InvalidVarsFileError.new(invalid_vars_file_render(path, bad, text, bad_index))
      end
      raise InvalidVarsFileError.new(invalid_vars_file_render(path, node, text))
    end

    private def self.invalid_vars_file_render(path : String, node : YAML::Any, text : String, item_index : Int32? = nil) : String
      message = "Invalid variable file contents."
      raw = node.raw
      if raw.is_a?(Bool)
        return "[ERROR]: #{message}\n#{unknown_bool_origin(raw)}\n\nVariable files must contain either a dictionary of variables, or a list of dictionaries.\n\n"
      end
      if raw.is_a?(Int64) || raw.is_a?(Float64)
        return "[ERROR]: #{message}\nOrigin: #{File.expand_path(path)}\n\nVariable files must contain either a dictionary of variables, or a list of dictionaries.\n\n"
      end
      if pos = vars_file_node_pos(text, node, item_index)
        return "[ERROR]: #{message}\n#{ErrorBlock.origin_context(File.expand_path(path), pos[0], pos[1])}\n\nVariable files must contain either a dictionary of variables, or a list of dictionaries.\n\n"
      end
      "[ERROR]: #{message}\nOrigin: #{File.expand_path(path)}\n\nVariable files must contain either a dictionary of variables, or a list of dictionaries.\n\n"
    end

    # The (line, column) of *node*'s start mark in *text*, from a fresh
    # source-map scan. A JSON document parses as JSON first in
    # ansible's loader, so its nodes carry no position - the caller
    # falls back to the file-level Origin then.
    private def self.vars_file_node_pos(text : String, node : YAML::Any, item_index : Int32? = nil) : YamlSourceMap::Pos?
      return nil if json_source_without_positions_text?(text)
      map = YamlSourceMap.scan(text)
      return map.at?(item_index.to_s) if item_index
      map.at?("")
    end

    private def self.json_source_without_positions_text?(text : String) : Bool
      memo = parse_memo
      if memo && (known = memo.json_texts[text]?)
        return known
      end
      parsed = JSON.parse(text) rescue nil
      answer = !parsed.nil?
      memo.json_texts[text] = answer if memo
      answer
    end

    # Load-time vars for static-import paths (get_vars at load): playbook_dir, role
    # defaults, play vars/vars_files, role exports. Statement vars:/extra-vars
    # layer on in try_parse_import_tasks; facts/inventory deliberately absent.
    def self.parse_time_vars(play : Play, playbook_dir : String?, role_defaults : Hash(String, JSON::Any)? = nil) : Hash(String, JSON::Any)
      vars = Hash(String, JSON::Any).new
      vars["playbook_dir"] = JSON::Any.new(File.expand_path(playbook_dir)) if playbook_dir
      vars["ansible_play_name"] = JSON::Any.new(play.name)
      # Lowest to highest, following VariableManager.get_vars: magic,
      # play.roles defaults, the task role's own defaults, play vars,
      # vars_files, then play-wide role exports.
      play.all_role_defaults.each { |key, value| vars[key] = value }
      role_defaults.try(&.each { |key, value| vars[key] = value })
      play.vars.each { |key, value| vars[key] = value }
      load_play_vars_files_into(vars, play, playbook_dir)
      play.all_role_vars.each { |key, value| vars[key] = value }
      vars
    end

    # vars_files: candidates in path_dwim_relative_stack order: <dir>/vars/<entry>
    # BEFORE <dir>/<entry> (issue #2796); skipped when entry starts vars/;
    # absolute/~/ entries bypass. Every caller must agree on this list.
    def self.vars_files_candidate_paths(rendered : String, dir : String) : Array(String)
      return [File.expand_path(rendered)] if rendered.starts_with?("/") || rendered.starts_with?("~")
      paths = [] of String
      unless rendered.split('/')[0] == "vars"
        # path_dwim_relative_stack joins <dir>/vars/<entry> WITHOUT
        # normalizing it, then checks os.path.exists on that raw path. A
        # relative entry carrying `..` therefore only reaches the target
        # when <dir>/vars actually exists; File.expand_path would collapse
        # vars/.. first and find <dir>/<entry> even with no vars dir.
        raw_vars_path = File.join(dir, "vars", rendered)
        paths << File.expand_path(raw_vars_path) if File.exists?(raw_vars_path)
      end
      paths << File.expand_path(rendered, dir)
      paths
    end

    # Loads the play's vars_files contents into *vars*, in ansible's
    # per-item first-existing-wins order. Each path is templated against
    # what is known so far plus extra-vars and magic (VariableManager
    # does exactly that for a vars_files entry), and an unreadable or
    # fact-dependent entry is skipped: the runtime loader reports it.
    private def self.load_play_vars_files_into(vars : Hash(String, JSON::Any), play : Play, playbook_dir : String?) : Nil
      dir = playbook_dir ? File.expand_path(playbook_dir) : Dir.current
      play.vars_files.each do |candidates|
        candidates.each do |candidate|
          # NOTE (#3299 follow-up, deliberately NOT reuse-hoisted):
          # temp is rebuilt per candidate because a found candidate
          # merges its file into *vars* (below) and extra-vars overlay
          # it - a substitutor hoisted above the loop would alias a
          # stale temp. Reuse needs restructuring (overlay once +
          # set_variable refresh on merge), left for a dedicated change.
          temp = vars.dup
          RunOptions.extra_vars.each { |key, value| temp[key] = value }
          rendered = memoized_vars_files_render(candidate, temp)
          next if rendered.includes?("{{")
          found = vars_files_candidate_paths(rendered, dir).find { |path| File.file?(path) }
          next unless found
          loaded = if (memo = parse_memo) && (known = memo.loaded_vars_files[found]?)
                     known
                   else
                     fresh = RoleLoader.load_vars_file(found)
                     memo.loaded_vars_files[found] = fresh if memo
                     fresh
                   end
          loaded.each { |key, value| vars[key] = value }
          break
        end
      end
    end

    # A mapping YAML node as the JSON-ish variable values the parser
    # threads around (the same conversion import_tasks: vars: uses).
    private def self.yaml_vars_hash(yaml : YAML::Any?) : Hash(String, JSON::Any)
      result = Hash(String, JSON::Any).new
      if hash = yaml.try(&.as_h?)
        hash.each { |key, value| result[key.to_s] = Vault.maybe_decrypt_json(Vault.yaml_value_to_json(value, typed_keys: true, time_mode: :marker)) }
      end
      result
    end

    # Every vars_files candidate resolvable from the play's own vars, in
    # ansible's first-existing-wins order. See check_vars_file_load. The
    # search is existence-only, as DataLoader.path_dwim_relative_stack's
    # os.path.exists is: a directory candidate wins and then fails the
    # read, where skipping non-files here let the play run on.
    private def self.check_play_vars_files(play : Play, playbook_dir : String) : Nil
      substitutor = VarSubstitutor.new(vars: play.vars)
      play.vars_files.each do |candidates|
        candidates.each do |candidate|
          rendered = begin
            substitutor.substitute(candidate)
          rescue
            candidate
          end
          next if rendered.includes?("{{")
          path = vars_files_candidate_paths(rendered, playbook_dir).find { |candidate_path| File.exists?(candidate_path) }
          next unless path
          check_vars_file_load(path)
          break
        end
      end
    end

    # Same warning for one play vars_files file, keyed off a parse of the
    # file itself (the caller only has a candidate path). Tolerant like
    # the runtime vars_files loader: a missing or unparseable file stays
    # silent - ansible-playbook does not abort for a vars_files entry it
    # cannot use either.
    def self.warn_reserved_toplevel_vars_file(path : String) : Nil
      return unless File.file?(path)
      begin
        keys = YAML.parse(File.read(path)).as_h?.try(&.keys.map(&.to_s))
      rescue IO::Error | YAML::ParseException
        # Silenced, as the old bare rescue silenced them all: File.read
        # raises IO::Error for a directory (read: Is a directory) and its
        # subclasses File::AccessDeniedError (a permission error) and
        # File::NotFoundError (the file vanished between the File.file?
        # check and the read); YAML.parse raises YAML::ParseException for
        # bad YAML and for invalid UTF-8 bytes. A vault-encrypted file
        # reaches neither: it parses as a plain scalar string, so as_h?
        # above is nil and the file simply stays silent below.
        return nil
      end
      return unless keys
      warn_reserved_toplevel_vars(path, keys)
    end

    # include_vars name: warning: only the name: value is a variable name (truthy
    # string), warned at the vars-apply point (issue #3003), Origin at the name:
    # value token (live-verified vs 2.21.6). Deduped on the formatted block.
    def self.warn_reserved_include_vars_name(source_file : String?, from_line : Int32, name : String) : Nil
      return unless RESERVED_VAR_NAMES.includes?(name)
      return unless sf = source_file
      return unless File.file?(sf)
      lines = source_lines(sf) || return
      found = locate_include_vars_name_value(lines, from_line, name) || return
      emit_reserved_warning(name, sf, lines, found, nil, true)
    end

    # The `name:` argument's own VALUE token within its task's lines - the
    # tag source ansible reports the warning at. The task's own `- name:`
    # opens the mapping with the same key at a shallower column, so the
    # DEEPEST `name:` whose value text matches wins (the argument sits
    # nested under `include_vars:`, in block or flow form). Best-effort like
    # every locator here: an unlocatable value warns nothing rather than
    # mislabeling the Origin.
    private def self.locate_include_vars_name_value(lines : Array(String), from_line : Int32, name : String) : Tuple(Int32, Int32)?
      best : Tuple(Int32, Int32)? = nil
      best_col = -1
      ((from_line - 1)...lines.size).each do |idx|
        line = lines[idx]
        break if task_entry_boundary?(line, idx, from_line)
        search = 0
        while (at = line.index("name:", search))
          search = at + "name:".size
          prefix = at > 0 ? line[0...at].rstrip : ""
          # Only a mapping key: nothing before it but whitespace (the
          # nested block form) or a flow-mapping separator (`{`/`,`); a
          # task's own `- name:` title line is never the argument.
          next unless prefix.empty? || prefix.ends_with?('{') || prefix.ends_with?(',')
          value_start = at + "name:".size
          while value_start < line.size && line[value_start] == ' '
            value_start += 1
          end
          next if value_start >= line.size
          value_end = line.size
          if prefix.ends_with?('{') || prefix.ends_with?(',')
            if stop = line.index(/[,\}]/, value_start)
              value_end = stop
            end
          end
          value_text = line[value_start...value_end].strip
          unquoted = value_text
          if unquoted.size >= 2 &&
             ((unquoted.starts_with?('"') && unquoted.ends_with?('"')) ||
             (unquoted.starts_with?('\'') && unquoted.ends_with?('\'')))
            unquoted = unquoted[1..-2]
          end
          next unless unquoted == name
          if value_start + 1 > best_col
            best_col = value_start + 1
            best = {idx, value_start + 1}
          end
        end
      end
      best
    end

    # A third-party strategy plugin named *name*, when one of Ansible's
    # loader paths carries it: the playbook-adjacent `strategy_plugins/`
    # directory comes first, then ANSIBLE_STRATEGY_PLUGINS (which
    # REPLACES the configured defaults) or ANSIBLE_HOME's and the
    # system-wide `plugins/strategy/`. A Python strategy plugin is
    # control-plane code driving Ansible's own iterator, which this
    # engine cannot execute, so finding one is what makes the play stop
    # at startup unless the retry fallback was opted into (issue #1657);
    # the playbook-adjacent `plugins/strategy/` directory is NOT a
    # loader path (live-verified path order vs ansible-core 2.21.6,
    # issue #1439).
    private def self.strategy_plugin_source(name : String, playbook_dir : String) : String?
      roots = [File.join(playbook_dir, "strategy_plugins")]
      roots.concat(PythonFilterRunner.configured_roots("strategy", "ANSIBLE_STRATEGY_PLUGINS"))
      roots.each do |root|
        candidate = File.join(root, "#{name}.py")
        return candidate if File.file?(candidate)
      end
      nil
    end

    # Non-builtin strategies are deprecated at load, then RUN by real - this engine
    # refuses them at startup (#1657) unless StrategyRetryFallback opts into the
    # degraded linear run (#1542), which adds no line beyond real's pair.
    STRATEGY_PLUGIN_DEPRECATION_MUTEX = Mutex.new
    @@strategy_plugin_deprecation_printed = false

    private def self.warn_third_party_strategy_deprecation : Nil
      return unless Krikri::DeprecationHint.enabled?
      STRATEGY_PLUGIN_DEPRECATION_MUTEX.synchronize do
        next if @@strategy_plugin_deprecation_printed
        @@strategy_plugin_deprecation_printed = true
        DeprecationHint.print_hint_once
        STDERR.puts "[DEPRECATION WARNING]: Use of strategy plugins not included in ansible.builtin are deprecated and do not carry any backwards compatibility guarantees. No alternative for third party strategy plugins is currently planned. This feature will be removed from ansible-core in a future release."
      end
    end

    # Same ansible-core 2.19 SourceContext format as
    # _internal/_errors/_error_utils.py's from_origin (the task-failure
    # Origin blocks in error_block.cr are this same algorithm): the caret
    # is drawn against the ORIGINAL column of a line ansible may itself
    # have cut down, so it is omitted whenever the column falls past what
    # is actually printed, and when the caret's own label would overrun
    # the 120-column budget the text leads and the caret trails the end.
    private def self.reserved_origin_block(path : String, lines : Array(String), line_num : Int, column : Int) : String
      # ErrorBlock.origin_context re-reads the file; the callers already
      # hold its lines, but for every regular file the rendered block is
      # identical (same 120-col truncation and caret logic, verified
      # against error_block.cr's annotated_source_lines) apart from the
      # trailing newline this form always carried.
      "#{ErrorBlock.origin_context(File.expand_path(path), line_num + 1, column)}\n"
    end

    # ansible-core 2.19's loader refuses at LOAD time (rc=4, on STDERR,
    # with the same Origin block shape as every other YAML error) any
    # file where an unquoted template parses as a collection used AS a
    # mapping key - `owner: {{ x }}` is a flow mapping whose KEY is a
    # flow mapping. Every other YAML error here comes from libyaml; this
    # one doesn't (libyaml accepts the file), so the position comes from
    # the source map's collection-key detection instead of a
    # ParseException. Callers run it wherever YAML text is about to be
    # parsed (playbook, role files, static imports), the way Ansible's
    # single DataLoader path covers all of them.
    def self.check_template_quoting(path : String, content : String) : Nil
      return unless (pos = YamlSourceMap.scan(content).collection_key_pos)
      raise YamlSyntaxError.new(path, content, pos[0], pos[1], YamlSyntaxError::QUOTING_MESSAGE)
    end

    # ansible-core's load_list_of_tasks warns (plain, uncolored) when a
    # statically imported file parses to nothing, naming the resolved path.
    def self.warn_empty_import(path : String, io : IO = STDERR) : Nil
      io << "[WARNING]: file #{path} is empty and had no tasks to include\n"
    end

    VARS_PROMPT_KEYS        = Set{"name", "prompt", "default", "private", "confirm", "encrypt", "salt_size", "salt", "unsafe"}
    VARIABLE_NAME_HELP      = "Variable names must be strings starting with a letter or underscore character, and contain only letters, numbers and underscores."
    JINJA_VARIABLE_KEYWORDS = Set{"None", "True", "not", "none", "true", "false", "False"}

    # Play-level templating context (play vars/vars_files, role defaults/vars
    # and extra-vars) - real's VariableManager.get_vars(play=play) minus
    # inventory/host facts. Shared by templated tags, vars_prompt fields and
    # the always-post-validated play keywords.
    def self.play_level_template_vars(play : Play, playbook_dir : String? = nil) : Hash(String, JSON::Any)
      dir = playbook_dir
      if dir.nil?
        source_file = play.source_file
        dir = source_file ? File.dirname(File.expand_path(source_file)) : Dir.current
      end
      vars = parse_time_vars(play, dir)
      RunOptions.extra_vars.each { |key, value| vars[key] = value }
      vars
    end

    # Renders templated tag entries against play-level vars before tag
    # matching/inheritance; a template that cannot resolve at parse time is
    # left raw for the runtime's own tag evaluation behavior.
    def self.render_play_tag_list(yaml : YAML::Any, play : Play?, playbook_dir : String? = nil, source_file : String? = nil, source_map : YamlSourceMap? = nil, prefix : String? = nil) : Array(Tag)
      tags = load_tag_list(yaml, source_file, source_map, prefix)
      return tags unless tags.any? { |tag| (text = tag.string_value) && Krikri.templated_text?(text) }
      return tags unless play
      vars = play_level_template_vars(play, playbook_dir)
      substitutor = VarSubstitutor.new(vars: vars)
      rendered = [] of Tag
      tags.each do |tag|
        text = tag.string_value
        unless text && Krikri.templated_text?(text)
          rendered << tag
          next
        end
        begin
          if VariableSubstitutor::Rerender.whole_span_top_level?(text)
            if structured = VariableSubstitutor::Rerender.whole_span_structured(vars, text)
              add_structured_tag(rendered, structured, tag)
              next
            end
          end
          value = substitutor.substitute(text, strict: true)
          rendered << (value.includes?("{{") || value.includes?("{%") ? tag : Tag.new(value, tag.origin))
        rescue
          rendered << tag
        end
      end
      rendered
    end

    # A templated tag keeps the native type real's templar returns: `{{ 2 }}`
    # stays an int, a templated list flattens (real's _flatten_tags), and a
    # None contributes no tag (None items vanish through _extend_value).
    private def self.add_structured_tag(into : Array(Tag), value : JSON::Any, source : Tag) : Nil
      case raw = value.raw
      when Nil
      when String
        into << Tag.new(raw, source.origin) unless raw.includes?("{{") || raw.includes?("{%")
      when Bool
        into << Tag.new(raw, source.origin)
      when Int64
        into << Tag.new(raw, source.origin)
      when Float64
        into << Tag.new(raw, source.origin)
      when Array(JSON::Any)
        raw.each do |item|
          case item_raw = item.raw
          when String  then into << Tag.new(item_raw, source.origin)
          when Bool    then into << Tag.new(item_raw, source.origin)
          when Int64   then into << Tag.new(item_raw, source.origin)
          when Float64 then into << Tag.new(item_raw, source.origin)
          end
        end
      else
        into << source
      end
    end

    # Validates every key of a play/task/block/include `vars:` mapping with
    # ansible's validate_variable_name wording and Python type repr.
    def self.validate_variable_mapping_names(hash : Hash(YAML::Any, YAML::Any), source_file : String?, source_map : YamlSourceMap?, path_prefix : String) : Nil
      hash.each_key do |key|
        validate_variable_name_key(key, source_file, source_map, path_prefix)
      end
    end

    private def self.validate_variable_name_key(key : YAML::Any, source_file : String?, source_map : YamlSourceMap?, path_prefix : String) : Nil
      raw = key.raw
      display = ""
      type_name : String? = nil
      valid = false
      origin_kind = :position
      case raw
      when String
        display = raw
        valid = variable_identifier?(raw) && !JINJA_VARIABLE_KEYWORDS.includes?(raw)
      when Bool
        display = raw ? "True" : "False"
        type_name = "bool"
        origin_kind = :bool
      when Nil
        display = "None"
        type_name = "NoneType"
        origin_kind = :none
      when Int64, Int32
        display = raw.to_s
        type_name = "int"
      when Float64
        display = PyDump.py_float_str(raw)
        type_name = "float"
      when Time
        text = Krikri.python_yaml_time_text(raw)
        display = text
        type_name = text.size > 10 ? "datetime" : "date"
      when Array
        type_name = "list"
      when Hash
        type_name = "dict"
      else
        display = key.to_s
        type_name = "object"
      end
      return if valid

      invalid = Krikri.invalid_variable_name_text(display, type_name, ->(rendered_text : String) { ResultDisplay.python_repr_string(rendered_text) })
      render = case origin_kind
               when :none
                 "[ERROR]: " + ErrorBlock.format_event(ErrorBlock::Node.new(invalid, help_text: VARIABLE_NAME_HELP))
               when :bool
                 "[ERROR]: " + ErrorBlock.format_event(ErrorBlock::Node.new(invalid,
                   source_context: unknown_origin_excerpt(display), help_text: VARIABLE_NAME_HELP))
               else
                 pos = variable_key_position(key, source_map, path_prefix)
                 if pos && source_file
                   "[ERROR]: " + ErrorBlock.format_event(ErrorBlock::Node.new(invalid,
                     source_context: ErrorBlock.origin_context(File.expand_path(source_file), pos[0], pos[1]),
                     help_text: VARIABLE_NAME_HELP))
                 else
                   "[ERROR]: " + ErrorBlock.format_event(ErrorBlock::Node.new(invalid, help_text: VARIABLE_NAME_HELP))
                 end
               end
      raise KeywordValueTypeError.new(render, 1)
    end

    private def self.variable_key_position(key : YAML::Any, source_map : YamlSourceMap?, path_prefix : String) : YamlSourceMap::Pos?
      return nil unless source_map
      text = case raw = key.raw
             when String then raw
             else             key.to_s
             end
      source_map.key_at?("#{path_prefix}/#{text}") || source_map.at?("#{path_prefix}/#{text}")
    end

    # Python str.isidentifier over the ASCII subset ansible's
    # validate_variable_name accepts.
    private def self.variable_identifier?(value : String) : Bool
      return false if value.empty?
      value.chars.each_with_index do |char, index|
        return false unless char.ascii_letter? || char == '_' || (index > 0 && char.ascii_number?)
      end
      true
    end

    # Renders a play keyword / vars_prompt field template. Whole `{{ }}`
    # spans recover their native type (ansible's templar does the same);
    # mixed text stays a string. Returns the undefined error instead of
    # raising so callers choose between a play-start keyword failure and a
    # load-time vars_prompt refusal.
    private def self.render_play_template_value(raw : String, vars : Hash(String, JSON::Any)) : {JSON::Any?, UndefinedVariableError?}
      value : JSON::Any? = nil
      raised : UndefinedVariableError? = nil
      begin
        rendered = VarSubstitutor.new(vars: vars).substitute(raw, strict: true)
        if VariableSubstitutor::Rerender.whole_span_exact?(raw)
          if structured = VariableSubstitutor::Rerender.whole_span_structured(vars, raw)
            value = structured
            return {value, raised}
          end
        end
        value = JSON::Any.new(rendered)
      rescue ex : UndefinedVariableError
        raised = ex
      end
      {value, raised}
    end

    # Python str() of a rendered JSON value for vars_prompt fields.
    private def self.python_str_for_template_value(value : JSON::Any) : String
      case raw = value.raw
      when String                                    then raw
      when Nil                                       then "None"
      when Bool                                      then raw ? "True" : "False"
      when Int64                                     then raw.to_s
      when Float64                                   then PyDump.py_float_str(raw)
      when Array(JSON::Any), Hash(String, JSON::Any) then ResultDisplay.python_repr(value)
      else                                                value.to_s
      end
    end

    # Python str() of a raw YAML value for vars_prompt fields: bools spell
    # True/False, None spells None and lists/dicts use Python's repr spacing.
    private def self.vars_prompt_field_string(field_value : YAML::Any) : String
      case raw = field_value.raw
      when String                                       then raw
      when Bool                                         then raw ? "True" : "False"
      when Nil                                          then "None"
      when Int64, Int32                                 then raw.to_s
      when Float64                                      then PyDump.py_float_str(raw)
      when Time                                         then Krikri.python_yaml_time_text(raw)
      when Array(YAML::Any), Hash(YAML::Any, YAML::Any) then RoleBoolKeywords.python_repr(field_value)
      else                                                   field_value.to_s
      end
    end

    private def self.vars_prompt_field_position(source_map : YamlSourceMap?, path : String) : YamlSourceMap::Pos?
      source_map.try(&.at?(path))
    end

    # A scalar mapping key resolved the way PyYAML/ansible compares Python
    # dict keys: True == 1 == 1.0, False == 0 == 0.0, None only None.
    struct DuplicateScanKey
      getter canonical : String
      getter repr : String
      getter origin_kind : Symbol # :position, :bool_unknown, :none

      def initialize(@canonical : String, @repr : String, @origin_kind : Symbol)
      end
    end

    # One duplicate-key warning occurrence, in document order.
    record DuplicateScanEntry,
      key : DuplicateScanKey,
      line : Int32,
      column : Int32

    # libyaml-event scanner for duplicate mapping keys. Unlike the string
    # scan in YamlSourceMap, this resolves scalar keys to Python values
    # (so 1 and true collide), handles `<<` merge-key overrides, and keeps
    # the duplicate key's own position/repr for ansible's warning text.
    class DuplicateKeyScanner
      getter entries = [] of PlaybookParser::DuplicateScanEntry
      @anchors = Hash(String, Array(PlaybookParser::DuplicateScanKey)).new

      def initialize(@parser : YAML::PullParser)
      end

      def scan : Nil
        @parser.read_stream do
          while @parser.kind.document_start?
            @parser.read_document do
              parse_value
            end
          end
        end
      end

      private def parse_value : Array(PlaybookParser::DuplicateScanKey)?
        case @parser.kind
        when .scalar?
          @parser.read_next
          nil
        when .alias?
          @parser.read_alias
          nil
        when .sequence_start?
          @parser.read_next
          until @parser.kind.sequence_end?
            parse_value
          end
          @parser.read_next
          nil
        when .mapping_start?
          anchor = @parser.anchor
          keys = parse_mapping
          @anchors[anchor] = keys if anchor && !keys.empty?
          keys
        else
          @parser.read_next
          nil
        end
      end

      private def parse_mapping : Array(PlaybookParser::DuplicateScanKey)
        @parser.read_next # consume mapping_start
        merged_keys = [] of PlaybookParser::DuplicateScanKey
        explicit = [] of {PlaybookParser::DuplicateScanKey, Int32, Int32}
        while !@parser.kind.mapping_end?
          if @parser.kind.scalar? && merge_key?
            @parser.read_next
            parse_merge_value(merged_keys)
            next
          end
          if @parser.kind.scalar?
            key_line, key_column = @parser.location
            parsed_key = parse_key
            parse_value
            explicit << {parsed_key, key_line, key_column} if parsed_key
          else
            parse_value
            parse_value
          end
        end
        @parser.read_next # consume mapping_end
        seen = Set(String).new
        keys = [] of PlaybookParser::DuplicateScanKey
        merged_keys.each do |merged|
          if seen.add?(merged.canonical)
            keys << merged
          end
        end
        explicit.each do |(explicit_key, dup_line, dup_column)|
          if seen.includes?(explicit_key.canonical)
            @entries << PlaybookParser::DuplicateScanEntry.new(explicit_key, dup_line, dup_column)
          else
            seen << explicit_key.canonical
            keys << explicit_key
          end
        end
        keys
      end

      private def merge_key? : Bool
        return false unless @parser.scalar_style.plain?
        return false unless @parser.value == "<<"
        tag = @parser.tag
        tag.nil? || tag == "tag:yaml.org,2002:merge"
      end

      private def parse_merge_value(merged_keys : Array(PlaybookParser::DuplicateScanKey)) : Nil
        case @parser.kind
        when .alias?
          anchor = @parser.anchor
          @parser.read_alias
          if target = anchor.try { |name| @anchors[name]? }
            target.each { |key| merged_keys << key }
          end
        when .sequence_start?
          @parser.read_next
          until @parser.kind.sequence_end?
            if @parser.kind.alias?
              anchor = @parser.anchor
              @parser.read_alias
              if target = anchor.try { |name| @anchors[name]? }
                target.each { |key| merged_keys << key }
              end
            else
              parse_value
            end
          end
          @parser.read_next
        when .mapping_start?
          anchor = @parser.anchor
          keys = parse_mapping
          @anchors[anchor] = keys if anchor && !keys.empty?
          keys.each { |key| merged_keys << key }
        else
          parse_value
        end
      end

      private def parse_key : PlaybookParser::DuplicateScanKey?
        return nil unless @parser.kind.scalar?
        line_text = @parser.value
        plain = @parser.scalar_style.plain?
        tag = @parser.tag
        @parser.read_next
        make_key(line_text, plain, tag)
      end

      private def make_key(text : String, plain : Bool, tag : String?) : PlaybookParser::DuplicateScanKey
        resolved : Nil | Bool | Int64 | Float64 | String | Time | Bytes = if !plain || tag == "tag:yaml.org,2002:str"
          text
        else
          YAML::Schema::Core.parse_scalar(text)
        end
        case resolved
        when Nil
          PlaybookParser::DuplicateScanKey.new("none", "None", :none)
        when Bool
          PlaybookParser::DuplicateScanKey.new(resolved ? "num:1" : "num:0",
            resolved ? "True" : "False", :bool_unknown)
        when Int64
          PlaybookParser::DuplicateScanKey.new("num:#{canonical_number(resolved.to_f64)}", resolved.to_s, :position)
        when Float64
          PlaybookParser::DuplicateScanKey.new("num:#{canonical_number(resolved)}",
            PyDump.py_float_repr(resolved), :position)
        when String
          PlaybookParser::DuplicateScanKey.new("str:#{resolved}", PythonRepr.string(resolved), :position)
        when Time
          text = Krikri.python_yaml_time_text(resolved)
          PlaybookParser::DuplicateScanKey.new("time:#{text}", PythonRepr.string(text), :position)
        when Bytes
          PlaybookParser::DuplicateScanKey.new("bytes:#{resolved}", PythonRepr.string(text), :position)
        else
          PlaybookParser::DuplicateScanKey.new("str:#{text}", PythonRepr.string(text), :position)
        end
      end

      private def canonical_number(value : Float64) : String
        return "nan" if value.nan?
        return "inf" if value.infinite? == 1
        return "-inf" if value.infinite? == -1
        return "0" if value == 0.0
        if value == value.trunc && value.abs < 1e16
          value.trunc.to_i64.to_s
        else
          value.to_s
        end
      end
    end

    # Scans *content* for duplicate mapping keys (Python-semantic key
    # equality plus YAML merge-key overrides), sorted into document order.
    private def self.scan_duplicate_map_keys(content : String) : Array(DuplicateScanEntry)
      parser = YAML::PullParser.new(content)
      scanner = DuplicateKeyScanner.new(parser)
      begin
        scanner.scan
      rescue YAML::ParseException
        return [] of DuplicateScanEntry
      ensure
        parser.close
      end
      entries = scanner.entries.dup
      entries.sort_by! { |entry| {entry.line, entry.column} }
      entries
    end

    # ansible-core 2.19 (constructor.py construct_mapping) prints, at LOAD
    # time and before any PLAY output, one warning per duplicate
    # mapping-key occurrence, with the Origin at the DUPLICATE (second)
    # key's own position and the help_text line after the excerpt:
    #   [WARNING]: Found duplicate mapping key 'bookworm'.
    #   Origin: /abs/path/pb.yml:6:7
    #   <up to two preceding source lines + the duplicate key's line>
    #        ^ column 7
    #   Using last defined value only.
    # The warning is cosmetic - the last value still wins. Public because
    # role_loader warns the same way for the vars/task files it loads
    # through the same YamlSourceMap scan. *io* exists for tests.
    def self.warn_duplicate_map_keys(path : String, source_map : YamlSourceMap, io : IO = STDERR) : Nil
      return unless File.file?(path)
      lines = source_lines(path) || return
      content = begin
        File.read(path)
      rescue
        return
      end
      entries = scan_duplicate_map_keys(content)
      if entries.empty? && !source_map.duplicate_keys.empty?
        # Keep the old scan as a fallback for a file whose event stream
        # cannot be rescanned (malformed/truncated content handled above).
        entries = source_map.duplicate_keys.map do |key, line, col|
          scan_key = DuplicateScanKey.new("str:#{key}", PythonRepr.string(key), :position)
          DuplicateScanEntry.new(scan_key, line, col)
        end
      end
      entries.each do |entry|
        key = entry.key
        if key.origin_kind == :none
          io << "[WARNING]: Found duplicate mapping key #{key.repr}. Using last defined value only.\n"
          next
        end
        io << "[WARNING]: Found duplicate mapping key #{key.repr}.\n"
        if key.origin_kind == :bool_unknown
          io << "Origin: <unknown>\n\n#{key.repr}\n"
        else
          io << reserved_origin_block(path, lines, entry.line - 1, entry.column)
        end
        io << "\nUsing last defined value only.\n\n"
      end
    end
  end
end
