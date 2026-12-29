require "../executor_vars_context"

module Krikri
  class TaskExecutor
    private def emit_loop_error_chain_text(path : String, lines : Array(String), name_idx : Int32,
                                           name_col : Int32, inner : String, cause_context : String?) : Nil
      text = String.build do |io|
        io << "[ERROR]: Task failed: " << inner << "\n"
        io << "\nTask failed.\n"
        io << origin_context_block(path, lines, name_idx + 1, name_col)
        io << "\n<<< caused by >>>\n\n"
        io << inner << "\n"
        io << cause_context if cause_context
        io << "\n"
      end
      text = ErrorBlock.collapse_positionless(text)
      return unless @@error_chain_seen.add?(text)
      puts text
    end

    # The [ERROR] block for an empty delegate_to: - the message, the task
    # name's Origin excerpt, and nothing else. Ansible's own error for this
    # has no "Task failed." line and no "<<< caused by >>>" section, unlike
    # the templating chain above, and Display dedups identical blocks, so
    # the same dedup set as the loop-error chain is used.
    private def emit_empty_delegate_error_block(task : Task) : Nil
      source = task_chain_source(task) || return
      path, lines, name_idx, name_col = source

      text = String.build do |io|
        io << "[ERROR]: Task failed: Empty hostname produced from delegate_to: \"" << task.delegate_to << "\"\n"
        io << origin_context_block(path, lines, name_idx + 1, name_col)
        io << "\n"
      end
      return unless @@error_chain_seen.add?(text)
      puts text
    end

    # The [ERROR]: chain block real 2.19.11 printed for a non-looped
    # delegate_to: templating failure (originally live-verified vs 2.19.11, issue
    # 661, wittdennis.kubernetes_node_uncordon): "Task failed." plus the
    # task name's Origin, then the raw inner message again with its
    # caused-by Origin at the defining var's value when the delegate_to:
    # template reaches a var whose own value fails (undefined name or
    # dict attribute miss, issue #3182), else the delegate_to: VALUE token
    # - real templates delegate_to: before when:, so the block appears
    # even behind `when: false`. The cause stanza pins the caret at the
    # value's first '{' (the quoted template's own opening brace, not the
    # quote). The caller marks the failed result
    # (_ansible_loop_error_emitted) so ResultDisplay does not print a
    # second, differently-shaped block, and the same dedup set as the
    # loop chain applies.
    private def emit_delegate_error_chain(task : Task, msg : String, host : Host? = nil) : Nil
      inner = strip_task_failed_prefix(msg)
      source = task_chain_source(task) || return
      path, lines, name_idx, name_col = source

      cause_context = nil
      # When the failure is a plain "'<name>' is undefined" and the
      # delegate_to: template reaches a var whose own value references
      # that name, real ansible points the cause at that DEFINING var's
      # value (the line where the var is defined, caret at the value's
      # opening quote), not at the delegate_to: token (originally live-verified vs
      # 2.19.x, issue #609) - the same chain resolution the loop error
      # path uses. A bare `delegate_to: "{{ undefined_var }}"` has no
      # defining var to find, so the cause stays on the delegate_to:
      # value token itself, as for every other inner message.
      if m = inner.to_s.match(/\A'([A-Za-z_][A-Za-z0-9_]*)' is undefined\z/)
        if origin = undef_chain_var_origin(task, m[1], reachable_from: task.delegate_to.to_s, host: host)
          cause_context = origin_context_for_file(origin)
        elsif task.delegate_to && (pos = locate_delegate_to_line(task, lines, name_idx, task.delegate_to.to_s))
          cause_context = origin_context_block(path, lines, pos[0] + 1, pos[1])
        end
      elsif inner.to_s.matches?(/\A(object of type '[^']+'|'#{Regex.escape(Krikri::LAZY_TEMPLATE_DICT_TYPE)} object') has no attribute .+\z/) &&
            (origin = value_failure_var_origin(task, inner.to_s, reachable_from: task.delegate_to.to_s, first_leaf: true, host: host))
        cause_context = origin_context_for_file(origin)
      elsif task.delegate_to && (pos = locate_delegate_to_line(task, lines, name_idx, task.delegate_to.to_s))
        cause_context = origin_context_block(path, lines, pos[0] + 1, pos[1])
      end

      emit_loop_error_chain_text(path, lines, name_idx, name_col, inner, cause_context)
    end

    # The delegate_to: value's own YAML origin, reusing
    # locate_conditional_origin's next-task-bounded scan for the keyword
    # line. The caret stays on the value token itself - the opening quote
    # of a quoted template - which is where real 2.19.11 pointed it
    # (originally live-verified vs 2.19.11, issue #661, delegate_to: "{{ ... }}").
    private def locate_delegate_to_line(task : Task, lines : Array(String), name_idx : Int32, raw : String) : {Int32, Int32}?
      locate_conditional_origin(task, lines, name_idx, "delegate_to", raw)
    end

    # A literal `with_items:`/`loop:` list has no loop-source template to
    # seed undef_chain_var_origin's reachability scan from - but ansible
    # still templates the items in document order and stops at the FIRST
    # failing one, and that item's caused-by Origin is the defining value
    # of the var it references (originally live-verified vs 2.19.11, issue #592,
    # opencore.keystores). Seeding the scan with each template-bearing
    # item's own text makes the first non-nil origin the first failing
    # item's defining var; items without `{{` (plain literals) and items
    # that never reach the missing name yield nil and fall through to the
    # failing-element behaviour.
    # HOST: the failing task's host, threaded into the scan's merged vars.
    # Real resolves the defining value in the SAME context the task ran
    # (facts included), so a defining var whose nested template reads a
    # FACT - ansibleguy.infra_mariadb's
    # `StandardOutput: "{{ 'syslog' if ansible_distribution_version == '10' else 'journal' }}"`
    # under `MARIADB_CONFIG: "{{ default_mariadb | combine(mariadb) }}"`,
    # issue #421 - must not fail the probe render on the FACT name instead
    # of `mariadb`: the message-equality gate would then reject the true
    # defining site and mis-pin the cause stanza at the loop item.
    private def literal_loop_item_origin_via(task : Task, &find : String -> FileVarOrigin?) : FileVarOrigin?
      return nil unless task.loop_kw.literal_kind
      items = task.loop_kw.items || return nil
      items.each do |item|
        next unless (text = item.as_s?) && text.includes?("{{")
        if origin = find.call(text)
          return origin
        end
      end
      nil
    end

    private def literal_loop_item_origin(task : Task, missing : String, host : Host? = nil) : FileVarOrigin?
      literal_loop_item_origin_via(task) do |text|
        undef_chain_var_origin(task, missing, reachable_from: text, host: host)
      end
    end

    # The same per-item scan for a NON-undefined failure message (an
    # attribute miss): a literal with_items/loop entry that READS a
    # variable whose own definition carries the miss points real's cause
    # stanza at that definition's value token, exactly as a templated
    # loop source does (issue #1846: hostname.yml's
    # `- "{{ freeIPA_server_ip_address }}"` over a role default reading
    # `hostvars[inventory_hostname]['ansible_enp0s8']`).
    private def literal_loop_item_value_failure_origin(task : Task, message : String, host : Host? = nil) : FileVarOrigin?
      literal_loop_item_origin_via(task) do |text|
        value_failure_var_origin(task, message, reachable_from: text, host: host)
      end
    end

    # The `[ERROR]:` chain block real 2.19.11 printed on stdout for a
    # loop-source / loop-item templating failure (originally live-captured):
    #
    #   [ERROR]: Task failed: 'nosuch' is undefined
    #
    #   Task failed.
    #   Origin: <the task's name key>
    #
    #   <<< caused by >>>
    #
    #   'nosuch' is undefined
    #   Origin: <the defining site of the value that referenced it>
    #
    # The cause's Origin comes from the same value-failure scan the
    # arg-finalization chain uses (undef_chain_var_origin); when no unique
    # defining var qualifies, the cause stanza prints without an Origin
    # rather than a mislabeled one. The caller marks the failed result
    # (_ansible_loop_error_emitted) so ResultDisplay does not print a
    # second, differently-shaped block for the same failure.
    private def emit_loop_error_chain(task : Task, msg : String, host : Host? = nil, cause_origin : String? = nil,
                                      failing_item_index : Int32? = nil) : Nil
      inner = strip_task_failed_prefix(msg)
      source = task_chain_source(task) || return
      path, lines, name_idx, name_col = source

      cause_context = nil
      if m = inner.to_s.match(/\A'([A-Za-z_][A-Za-z0-9_]*)' is undefined\z/)
        # The loop source's raw text seeds the reachability scan and
        # first_leaf picks the first failing leaf: real templates the loop
        # source itself in document order and stops at its first failing
        # leaf, so when that source reaches a dict-of-lists var while an
        # unrelated var also references the same undefined name, the
        # caused-by Origin is that first leaf's position - not the first
        # textually-matching var elsewhere in the file (issue #359,
        # Rheinwerk.update_sshd_config).
        # A literal item list has no loop_kw.template to seed from, so the
        # all-layers scan below sees every var that references the name
        # and stays ambiguous; the first failing item's chain decides it.
        # A lookup('template') miss already knows its own file, which
        # overrides every playbook-var heuristic here.
        if cause_origin
          cause_context = cause_origin
        elsif origin = literal_loop_item_origin(task, m[1], host)
          cause_context = origin_context_for_file(origin)
        elsif origin = undef_chain_var_origin(task, m[1], reachable_from: task.loop_kw.template, first_leaf: !task.loop_kw.template.nil?, host: host)
          cause_context = origin_context_for_file(origin)
        elsif task_has_loop_source?(task) && (pos = locate_loop_source_line(lines, task, missing: m[1]))
          # An UNDEFINED loop source (`loop: "{{ wordpress_sites }}"`) has
          # no defining var for undef_chain_var_origin to find - but real
          # still pins the cause stanza's Origin at the loop keyword's
          # VALUE token, the reference site itself (originally live-verified vs
          # 2.19.11: `loop: "{{ wordpress_sites }}"` reports the loop
          # line/column with the usual excerpt+caret, issue #12,
          # armov.zabbix_agent2_lit_trellis_custom). Without this the
          # caused-by stanza printed with no Origin block at all. The
          # undefined name goes along so a literal list's Origin lands on
          # the failing ELEMENT rather than the first one (issue #228).
          cause_context = origin_context_block(path, lines, pos[0] + 1, pos[1])
        end
      elsif inner.to_s.starts_with?("'#{Krikri::LAZY_TEMPLATE_DICT_TYPE} object'") &&
            task_has_loop_source?(task) &&
            (origin = value_failure_var_origin(task, inner.to_s))
        # An empty-string subscript key fails inside the loop source's
        # variable (`zk_hosts_list: '{{ groups[zk_inventory_group] ... }}'`
        # consumed by `loop: '{{ zk_hosts_list }}'`); real 2.19.11 pointed
        # the cause stanza at that variable's defining value, not at the
        # loop keyword (originally live-verified, issue #319).
        cause_context = origin_context_for_file(origin)
      elsif inner.to_s.starts_with?("'#{Krikri::LAZY_TEMPLATE_DICT_TYPE} object' has no attribute") &&
            task_has_loop_source?(task) &&
            (pos = locate_loop_source_line(lines, task))
        # An empty-string subscript key evaluated DIRECTLY inside the loop
        # source (`with_items: "{{ groups[tinc_boot_entry_group] }}"` with
        # the group-name var defaulting to '' - reddec.tinc_boot, issue
        # 808) has no defining var for value_failure_var_origin to find,
        # so the #319 branch above declines; real 2.19.11 then pinned the
        # cause stanza at the loop keyword's VALUE token like any other
        # unresolvable loop source (originally live-verified vs 2.19.11).
        cause_context = origin_context_block(path, lines, pos[0] + 1, pos[1])
      elsif inner.to_s.matches?(/\Aobject of type '[^']+' has no attribute .+\z/) &&
            task_has_loop_source?(task)
        # When the loop source reads a variable whose OWN value reproduces
        # the miss (`ssh_known_hosts: "{{ groups['servers'] }}"` in
        # defaults/main.yml, consumed by a `with_items: "{{ var }}"`), real
        # pins the cause at that definition's value token - the same chain
        # resolution the template action's attribute-miss uses (issue
        # 1824, jedimt.ssh). The loop keyword's VALUE token stays the
        # fallback for a source that carries the miss itself (`loop:
        # "{{ sensu_backend.namespaces }}"` over a dict-literal var, issue
        if origin = value_failure_var_origin(task, inner.to_s, reachable_from: task.loop_kw.template, first_leaf: !task.loop_kw.template.nil?, host: host)
          cause_context = origin_context_for_file(origin)
        elsif task.loop_kw.template.nil? &&
              (origin = literal_loop_item_value_failure_origin(task, inner.to_s, host))
          # A literal item list has no loop_kw.template to seed the scan from,
          # so each entry's own text supplies the reachability seed in turn
          # (issue #1846). A source that carries the miss itself
          # (`loop: "{{ d.ns }}"` over a dict literal, issue #239) still
          # lands on the loop keyword's token below.
          cause_context = origin_context_for_file(origin)
        elsif (pos = locate_loop_source_line(lines, task, element_index: failing_item_index)) ||
              (pos = locate_loop_source_line(lines, task))
          # A literal item list whose element's OWN template carries the
          # miss (`- "{{ etcd_config['data-dir'] }}"` over a `{}` default) has
          # no defining var to name, so real pins the cause stanza at that
          # element's value token - the position of the Templar call that
          # raised (igor_nikiforov.etcd, issue #2001).
          cause_context = origin_context_block(path, lines, pos[0] + 1, pos[1])
        end
      elsif inner.to_s.matches?(/\A(#{Regex.escape(Krikri::LAZY_TEMPLATE_DICT_TYPE)}|#{Regex.escape(Krikri::LAZY_TEMPLATE_LIST_TYPE)}) object has no element .+\z/) &&
            task_has_loop_source?(task) &&
            (pos = locate_loop_source_line(lines, task))
        # A loop source that IS defined but has the wrong shape (`loop:
        # "{{ sensu_backend.namespaces }}"` with sensu_backend a dict)
        # gets the same loop-VALUE-token Origin on its cause stanza as
        # the undefined case above - originally live-verified vs 2.19.11, issue
        # 239. No `missing:` name: there is no undefined variable for
        # the element-narrowing to key on.
        cause_context = origin_context_block(path, lines, pos[0] + 1, pos[1])
      end

      emit_loop_error_chain_text(path, lines, name_idx, name_col, inner, cause_context)
    end
  end
end
