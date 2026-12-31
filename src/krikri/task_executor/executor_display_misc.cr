require "./executor"
require "../ssm_settings"

module Krikri
  class TaskExecutor
    # Emits ansible-playbook's unreachable report for *host*:
    # the `[ERROR]: Task failed:` block (with the task's own Origin when
    # the failing task has a source position - the implicit Gathering
    # Facts task has none, live-verified vs 2.19.11) followed by the
    # `fatal: [host]: UNREACHABLE! => {...}` line, then books the result
    # as either ignored (ignore_unreachable:) or unreachable, halting
    # the host in the latter case.
    #
    # *task* is nil for the implicit Gathering Facts task's own report;
    # *ignore* carries the play-level `ignore_unreachable:` for that case
    # (ansible's implicit setup task inherits it like any other task).
    # *delegate_target* carries the delegate's name for a delegated task's
    # unreachable - Ansible's default callback stamps `host -> delegate`
    # on every line of a delegated task straight from the task keyword
    # (CallbackBase.host_label), so the fatal line reads
    # `fatal: [origin -> delegate]: UNREACHABLE!` even though the stats
    # are booked on the origin host alone.
    # With emit: false the report text is buffered instead (see
    # flush_pending_unreachable): run_task_batch books unreachable hosts
    # BEFORE its abort/halt decisions but must print the report under
    # the task banner, which is decided afterwards.
    # *msg_override* carries a failure the TRANSPORT already worded itself
    # (su's become handshake names its own reason and collected streams);
    # every ssh-shaped unreachable leaves it nil and gets the
    # "Failed to connect to the host via ssh: ..." lead derived below.
    private def report_unreachable(task : Task?, host : Host, ssh_error : String? = nil, no_log : Bool = false, emit : Bool = true, delegate_target : String? = nil, delegate_host : Host? = nil, ignore : Bool = false, msg_override : String? = nil) : String
      ignored = ignore || task.try(&.ignore_unreachable?) == true
      # A delegated task's transport failure is reported against the host
      # ansible actually dialled: its msg embeds the DELEGATE's connection
      # host (the pipelined "Data could not be sent to remote host" lead
      # names it verbatim), never the origin's inventory name
      # (live-verified vs 2.21.6, issue #1681).
      msg_host = delegate_host || host
      connection_host = msg_host.vars["ansible_host"]?.try(&.as_s?) || msg_host.name
      # Ansible embeds the transport's own error text in the msg
      # ("Task failed: Failed to connect to the host via ssh: ssh:
      # connect to host ...: Connection refused", live-verified vs
      # 2.19.11 at both the implicit Gathering Facts task and a regular
      # task). The known-unreachable paths have no fresh error of their
      # own: they fall back to the pre-upload pass's recorded transport
      # error (unreachable_ssh_errors), then to the bare connection
      # host, which is what this always printed before.
      #
      # no_log redaction applies on the unreachable path too (Ansible honors no_log there): the SSH transport error can echo
      # task context (a command line, a URL with embedded credentials)
      # the task asked to keep out of the output.
      detail = ssh_error.try { |err| PluginStagingRefusalError.refusal_text?(err) || SSHManager::RemoteStagingFailureError.staging_failure_text?(err) ? err.strip : ssh_transport_detail(err) } ||
               @unreachable_ssh_errors[host.name]? || connection_host
      # The lead is pipelining-dependent (SSHUnreachableMsg): ansible's ssh
      # plugin only reaches the "Data could not be sent" wrap when the
      # failing exec carried pipelined module data. Only the host's own var
      # layer is consulted here - this path has no task vars context.
      inner = if PluginStagingRefusalError.refusal_text?(detail) || SSHManager::RemoteStagingFailureError.staging_failure_text?(detail)
                detail
              else
                SSHUnreachableMsg.unreachable_msg(detail, msg_host.vars, msg_host)
              end
      # Under no_log the transport's text is replaced in the [ERROR] block
      # and the result line carries only the censored payload
      # (live-verified vs 2.21.6, issue #2970).
      msg = no_log ? "Task failed: Failed to connect to the host via ssh: <error censored due to no log>" : (msg_override || "Task failed: #{inner}")
      report = String.build do |io|
        if Krikri::Oneline.enabled?
          # The oneline callback's unreachable shape: `host | UNREACHABLE!:
          # <msg>` with the RAW msg text (not the JSON-quoted fatal dump).
          # The delegated label rides the host slot the same way the
          # default callback's fatal line carries it.
          host_label = delegate_target ? "#{host.name} -> #{delegate_target}" : host.name
          detail_msg = no_log ? "" : inner
          io << "#{host_label} | UNREACHABLE!: #{detail_msg}".colorize(:red)
          io << "\n"
        else
          origin = task.try { |failed_task| ResultDisplay.error_origin_context(failed_task) }
          # Ansible's UNREACHABLE error is one plain "Task failed: <ssh
          # error>" block with the Origin under it - no "Task failed." head
          # and no "<<< caused by >>>" chain - for delegated tasks too,
          # whatever the ORIGIN host's own connection is (issue #650,
          # live-verified vs 2.19.11 on the udelarinterior.proxmox_create_kvm
          # repro with both a local and an ssh origin). The two-segment shape
          # a pipelined controller shows instead comes from the ssh failure
          # surfacing inside interpreter-discovery handling, which only
          # happens when ANSIBLE_PIPELINING is on (the role rounds run with
          # every ANSIBLE_* env var stripped); this engine's upload-then-exec
          # flow is the non-pipelined shape's analogue, so it keeps the plain
          # block. Live-verified plain too: an implicit Gathering Facts host
          # that dies mid-run and a reboot handler whose post-timeout cleanup
          # fails over ssh (no Origin for the former, since it has no task).
          ErrorBlock.emit_to(io, ErrorBlock::Node.new(msg, source_context: origin))
          unreachable_host_label = delegate_target ? "#{host.name} -> #{delegate_target}" : host.name
          dump = no_log ? %({"censored": #{ResultDisplay::NO_LOG_CENSORED_MESSAGE.to_json}, "changed": false}) : %({"changed": false, "msg": #{msg.to_json}, "unreachable": true})
          io << "fatal: [#{unreachable_host_label}]: UNREACHABLE! => #{dump}".colorize(:red)
          io << "\n"
        end
      end

      if ignored && !Krikri::Oneline.enabled?
        # Ansible prints a bare "...ignoring" line right after the fatal
        # UNREACHABLE! line for an ignored unreachable task
        # (live-verified vs ansible-core 2.21.5, issue #1480).
        report += "#{"...ignoring".colorize(:red)}\n"
      end

      if emit
        print report
      else
        @pending_unreachable_output << report
      end

      stats = @results[host.name]
      if ignored
        # Counted as ok AND ignored, matching Ansible's own recap
        # for an ignored unreachable task.
        stats["ok"] += 1
        stats["ignored"] += 1
      else
        stats["unreachable"] += 1
        @halted_hosts << host.name
      end
      msg
    end

    # Buffered unreachable reports from report_unreachable(emit: false).
    @pending_unreachable_output : Array(String) = [] of String

    # Prints the unreachable reports buffered by run_task_batch's
    # pre-banner booking pass, now that the task banner is out.
    private def flush_pending_unreachable(pending : Array(Host)) : Nil
      return if pending.empty?
      pending.size.times { print @pending_unreachable_output.shift }
    end

    # The ssh transport's own error line inside an upload/exec failure
    # message ("Failed to upload <local> to <remote>: ssh: connect to
    # host ...: Connection refused"): ansible's unreachable msg embeds
    # only that part, never this engine's upload framing. Falls back to
    # the text past a leading "Failed to connect..." wrap when the text
    # carries no `ssh: ` segment - a silent mid-execution drop's
    # "Connection closed by ...", say, or an auth failure whose stderr is
    # the ssh client's own multi-line block (the known-hosts warning line
    # plus the `user@host: Permission denied (...)` line BOTH ride
    # ansible's unreachable msg, live-verified vs 2.19.11 - the issue-#887
    # role's rejected `ansible_ssh_user: core` default shows exactly that
    # two-line stderr).
    private def ssh_transport_detail(message : String) : String
      stripped = message.strip
      # This engine's own framings never reach ansible's msg: the
      # connection-failure wrap the dispatch rescues add, and the
      # "Failed to upload <local> to <remote>: " prefix the upload
      # machinery raises with.
      unframed = stripped.sub(/\AFailed to connect to the host via ssh: /, "")
      unframed = unframed.sub(/\AFailed to upload \S+ to \S+: /, "")
      # A transfer failure already carries its own complete lead ("Failed
      # to connect to the host via scp: ..." from ssh.py's
      # _file_transport_command, issue #3595): keep it verbatim rather than
      # letting the scp-session-tail strip or the "via ssh" wrap rewrite it.
      return unframed.chomp if unframed.starts_with?("Failed to connect to the host via ")
      # scp's own session-close line trails the auth failure on this
      # engine's scp transfer; ansible's ssh connection plugin has no scp
      # session of its own, so its stderr never carries one.
      detail = unframed.gsub(/\n?scp: Connection closed\z/, "")
      detail = detail[/\bssh: .*$/m]?.try(&.strip) || detail.chomp
      # When the session-close line was the ONLY thing scp printed, stripping
      # it must not leave the empty tail of a truly silent ssh death (issue
      # #2106): report what the failed transfer actually said (issue #3594).
      detail.empty? ? unframed.chomp : detail
    end

    # Ansible templates a task's `name:` leniently through
    # ReplacingMarkerBehavior (the Ansible module _post_validate_name):
    # every undefined span becomes a numbered
    # `<< error N - 'x' is undefined >>` placeholder IN the displayed
    # name, and every name-templating CONTEXT exits by emitting
    # `[WARNING]: Encountered N template error(s).` block(s) on stderr -
    # one block per consecutive run of same-origin errors - with the
    # ORIGIN OF THE FAILING VALUE'S DEFINING SITE: the task's own file
    # for a direct `{{ undefined }}` in the name, but the file/line where
    # a nested variable's value was DEFINED (role vars/main.yml, play
    # vars, the inventory line, ...) once the render recurses into it.
    # Live-verified against ansible-core 2.19.11: the warning fires even
    # when the task is when:-skipped, the error counter is shared across
    # contexts within one task's name (and restarts per task), a nested
    # MULTI-part value's context completes (and numbers its errors)
    # before the enclosing context's own errors, and identical warning
    # text dedups to one display per run.
    @@name_warning_seen = Set(String).new

    # Per-name-render error state: the shared counter (numbers are
    # assigned when a context completes, not when its error occurs -
    # a nested context's errors number first) and the placeholder prefix
    # markers embed while their number is still unknown.
    private class NameTemplateErrorState
      property counter = 0
      getter placeholder_prefix : String

      # Random per render: a resolved variable's VALUE could otherwise
      # collide with a fixed sentinel and corrupt the final marker text.
      # The \uE001 suffix terminates the index digits, so the prefix need
      # not be digit-free on its trailing side.
      PLACEHOLDER_SUFFIX = "\uE001"

      def initialize
        @placeholder_prefix = "\uE000#{Random::Secure.hex(8)}\uE000"
      end

      def marker(index : Int32) : String
        "#{@placeholder_prefix}#{index}#{PLACEHOLDER_SUFFIX}"
      end

      def markers(range : Range(Int32, Int32)) : String
        range.map { |i| marker(i) }.join
      end

      def take(count : Int32) : Array(Int32)
        numbers = ((counter + 1)..(counter + count)).to_a
        @counter += count
        numbers
      end
    end

    # One name-templating context: the template text being rendered (the
    # name itself, or a nested variable's multi-part value) plus the
    # origin its errors are reported against (overridable per error -
    # a nested SINGLE-expression value's failure joins the enclosing
    # context but carries the nested value's own origin, live-verified:
    # `dx: "{{ undef_d }} {{ ex }}"`, `ex: "{{ undef_e }}"` numbers
    # undef_d 1 and undef_e 2 with each error's OWN defining file).
    private class NameTemplateContext
      property origin : VarOrigin? = nil
      getter errors = [] of {String, VarOrigin?}

      def push(msg : String, origin : VarOrigin?) : Int32
        @errors << {msg, origin}
        @errors.size - 1
      end
    end

    private def render_task_name_for_display(task : Task, host : Host) : String
      render_task_display_names(task, host)[0]
    end

    private def render_task_display_label(task : Task, host : Host) : String
      render_task_display_names(task, host)[1]
    end

    # Real ansible-playbook's default callback strips `task.get_name()`,
    # the COMPOSED "role : name" label, at both ends (2.19.11,
    # live-verified: `name: "configure daemon "` prints `TASK [configure
    # daemon]`, and a template rendering to an empty tail like "Install
    # thing {{ v }}" with v="" prints `TASK [Install thing]`). A role
    # task whose name starts with a space therefore keeps that space next
    # to the prefix's own trailing space (`TASK [role :  | task]`);
    # stripping the bare name before prepending the prefix collapsed the
    # two into one (issue #3185).
    private def render_task_display_names(task : Task, host : Host) : {String, String}
      with_task_inherited_loop_item_fact(task) do
        raw = untrimmed_task_name_for_display(task, host)
        {raw.strip, "#{task_role_prefix(task)}#{raw}".strip}
      end
    end

    private def untrimmed_task_name_for_display(task : Task, host : Host) : String
      # Real never templates the role-synthesized arg-spec validation
      # task's name (its `name` is built in Python, so 2.19's
      # template-trust model never treats it as a template): a
      # short_description containing `{{ role_name }}` (trallnag.endlessh,
      # issue #856) or even the always-defined `{{ inventory_hostname }}`
      # banners RAW, with no marker rewriting or warning - while a regular
      # task's `name:` from YAML templates normally. Must also skip the
      # lenient `{%`/`{#` path below.
      return task.name if task.validate_argument_spec_kw.c_auto_name?
      return name_template_with_blocks(task, host) if (task.name.includes?("{%") || task.name.includes?("{#")) && !task.name.includes?("{{")
      return task.name unless task.name.includes?("{{")
      # An unnamed task's header is its action spelling verbatim: real
      # prints `TASK [{{ pm }}]` for `action: "{{ pm }} ..."`, it never
      # renders the module-name template into the banner.
      return task.name if task.templated_action && !task.has_explicit_name?
      # Real's IncludeRole#get_name prints the include_role:/import_role:
      # directive's role-name argument RAW ("action : <raw role arg>") -
      # the banner is never rendered, unlike a task's own `name:`
      # (nabello.big_bang: `include_role: name: "{{ install_gnu_role_name
      # }}"` banners the literal template, live-verified vs 2.19.11).
      # Only an explicit task-level `name:` renders.
      return task.name if task.include_role? && !task.has_explicit_name?
      return name_template_with_blocks(task, host) if task.name.includes?("{%") || task.name.includes?("{#")

      # Name templating, like loop-source resolution, runs before Ansible's
      # `ansible_ssh_user`/`_host`/`_port` alias synthesis: hannseman.raspbian's
      # `name: setup ssh user {{ ansible_ssh_user }}` banners as
      # `<< error 1 - 'ansible_ssh_user' is undefined >>` while the same
      # reference in the task's args resolves.
      vars_context = build_vars_context(task, host, include_legacy_ssh_aliases: false)
      substitutor = VarSubstitutor.new(vars: vars_context, host_name: host.name)

      state = NameTemplateErrorState.new
      top = NameTemplateContext.new
      top.origin = name_value_origin(task)
      # Ansible compiles the WHOLE name template before rendering a byte
      # (issue #3526): a compile failure replaces the entire name with
      # one marker and no surrounding text. Checked before any chunk
      # renders, so no partial errors precede it.
      if (compile_msg = name_template_compile_error(task.name, vars_context))
        idx = top.push(compile_msg, top.origin)
        return complete_name_context(top, state, state.marker(idx))
      end
      # A gathered fact's top-level alias read from the name: deprecates
      # with the name VALUE token as its Origin (live-verified against
      # 2.21.6: `- name: "task for {{ ansible_os_family }}"` points at
      # the value's opening quote), so the render carries its param site.
      VarSubstitutor.set_current_task_param(task.source_file, task.source_line, "name", task.name)
      begin
        rendered = marker_render_chunks(task.name, substitutor, vars_context, task, host, top, state, 0, nil)
      ensure
        VarSubstitutor.pop_current_task_param
      end
      complete_name_context(top, state, rendered)
    rescue e
      raise e unless render_failure?(e)
      task.name
    end

    # Ansible's name templating applies its ReplacingMarkerBehavior at
    # EVERY recursion level, not just the name's own top-level spans: a
    # span whose variable's own stored value is unrendered Jinja gets
    # that value rendered chunk-wise too, each failing sub-expression
    # annotated individually while resolvable literals and sibling
    # expressions survive (andrewrothstein.nats, round 2300765). The
    # error counter is shared across levels, matching Ansible's per-name
    # numbering.
    private MAX_NAME_MARKER_DEPTH = 8

    private def strip_quoted_literals(span : String) : String
      span.gsub(/'[^']*'/, " ").gsub(/"[^"]*"/, " ")
    end

    private def render_child_context(raw : String, origin : VarOrigin?, substitutor : VarSubstitutor, vars_context : Hash(String, JSON::Any), task : Task, host : Host, state : NameTemplateErrorState, depth : Int32) : String
      child = NameTemplateContext.new
      child.origin = origin
      child_out = marker_render_chunks(raw, substitutor, vars_context, task, host, child, state, depth + 1, nil)
      complete_name_context(child, state, child_out)
    end

    private def marker_render_chunks(text : String, substitutor : VarSubstitutor, vars_context : Hash(String, JSON::Any), task : Task, host : Host, ctx : NameTemplateContext, state : NameTemplateErrorState, depth : Int32, error_origin : VarOrigin?) : String
      text = strip_jinja_whitespace_control(text)
      # A nested variable value is compiled as one template too (issue
      # #3526): its compile failure is a single marker replacing the
      # VALUE, while the enclosing name's literals survive. Runtime
      # failures keep the chunk-wise render below.
      if (compile_msg = name_template_compile_error(text, vars_context))
        idx = ctx.push(compile_msg, ctx.origin)
        return state.marker(idx)
      end
      pieces = [] of String
      pos = 0
      aborted = false
      while !aborted && (start = text.index("{{", pos))
        stop = text.index("}}", start) || break
        pieces << text[pos...start]
        span = text[start..stop + 1]
        if (m = span.match(/\A\{\{\s*([A-Za-z_][A-Za-z0-9_]*)\s*\}\}\z/))
          pieces << render_bare_name_span(m[1], span, substitutor, vars_context, task, host, ctx, state, depth, error_origin)
        else
          span_text, aborted = render_complex_name_span(span, substitutor, vars_context, task, host, ctx, state, depth, error_origin)
          pieces << span_text
        end
        pos = stop + 2
      end
      # An aborting span ends the template run mid-render (live-verified
      # vs 2.19.11, p20 probe): the trailing text is never rendered and
      # later spans are never even evaluated.
      pieces << text[pos..] unless aborted
      pieces.join
    end

    # A bare `{{ name }}` span. Its failure never aborts the enclosing
    # template run - the span is replaced by its error marker(s) and
    # rendering continues (live-verified: `{{ a }}{{ b }}` yields two
    # markers, no truncation).
    private def render_bare_name_span(name : String, span : String, substitutor : VarSubstitutor, vars_context : Hash(String, JSON::Any), task : Task, host : Host, ctx : NameTemplateContext, state : NameTemplateErrorState, depth : Int32, error_origin : VarOrigin?) : String
      begin
        # output: true - the banner text is a final user-facing rendering,
        # and real renders a container there as Python repr, not JSON
        # (issue #86: `name: install {{ pkg_list }}` prints
        # `TASK [install ['ntp']]`). Same for the other substitute calls
        # below that produce displayed name text.
        strict_out = substitutor.substitute(span, strict: true, output: true)
        # A clean strict render can still hide a failing nested value:
        # `{{ v }}` with v = "pre {{ 'x' | from_json }} post" substitutes
        # leniently to the raw template. Render the raw value through
        # the marker chunks instead (issue #3526).
        if (raw_value = bare_var_raw_template(span, vars_context)) && depth < MAX_NAME_MARKER_DEPTH &&
           (rendered_raw = nested_value_marker_render(raw_value, substitutor, vars_context, task, host, name))
          return rendered_raw
        end
        return strict_out
      rescue e : UndefinedVariableError
        raw_template = depth < MAX_NAME_MARKER_DEPTH ? bare_var_raw_template(span, vars_context) : nil
        if raw_template
          origin = var_origin_for(task, host, name)
          if single_span_template?(raw_template)
            inner = VarSubstitutor.whole_span_expression(raw_template)
            if inner.match(/\A[A-Za-z_][A-Za-z0-9_]*\z/)
              # A value that IS exactly one bare-variable reference keeps
              # the propagation semantics: its failure joins THIS context
              # carrying the nested value's own origin, and a chain of
              # them keeps re-pointing the override at the immediately
              # failing definition (live-verified: p2/p8 shapes).
              return marker_render_chunks(raw_template, substitutor, vars_context, task, host, ctx, state, depth + 1, origin || error_origin)
            end
            # A value that is one COMPLEX expression fails as its own
            # self-truncating run (live-verified p16: error 1 is the
            # expression's own error and error 2 "template potentially
            # truncated", both at the value's defining site) and the
            # marker text it leaves behind is consumed LENIENTLY by the
            # enclosing template - p17: the outer name's literals
            # survive and the outer run adds no truncation of its own.
            return render_child_context(raw_template, origin, substitutor, vars_context, task, host, state, depth)
          end
          # A multi-part value (`"{{ a }} {{ b }}"`) renders chunk-wise
          # with each failing span annotated individually; the enclosing
          # template continues with the marker text inline (p7/p21).
          return render_child_context(raw_template, origin, substitutor, vars_context, task, host, state, depth)
        end
        # A value carrying `{%`/`{#` tags renders as its own SEGMENTED
        # run (block_marker_render_value): ansible keeps the partial
        # output up to the failure and truncates there, with the errors
        # carried at the value's defining site (andrewrothstein.openjdk,
        # issue #419). A construct the renderer cannot decide keeps the
        # collapsed single marker.
        if (block_raw = block_var_raw_template(span, vars_context)) && depth < MAX_NAME_MARKER_DEPTH
          child = NameTemplateContext.new
          child.origin = var_origin_for(task, host, name)
          if (child_out = block_marker_render_value(block_raw, substitutor, vars_context, task, host, child, state, depth + 1))
            return complete_name_context(child, state, child_out)
          end
        end
        idx = ctx.push(e.message.to_s, error_origin || ctx.origin)
        return state.marker(idx)
      rescue e : VariableSubstitutor::FilterEngine::FilterFailureError
        # A variable whose own stored template fails at runtime (the
        # strict substitute surfaces the plugin failure here): render
        # the raw value chunk-wise so the marker carries the failure
        # in place (issue #3526).
        if (raw_value = bare_var_raw_template(span, vars_context)) && depth < MAX_NAME_MARKER_DEPTH &&
           (rendered_raw = nested_value_marker_render(raw_value, substitutor, vars_context, task, host, name))
          return rendered_raw
        end
        idx = ctx.push(e.message.to_s, ctx.origin)
        return state.marker(idx)
      rescue e
        # A non-undefined span failure (bad filter, syntax) is not a
        # Marker in real either - keep the old lenient render for it.
        # The exception: a variable whose own stored value fails to
        # compile (its strict substitute surfaces the value's failure
        # here) renders through the marker chunks (issue #3526).
        raise e unless render_failure?(e)
        if (raw_value = bare_var_raw_template(span, vars_context)) && depth < MAX_NAME_MARKER_DEPTH &&
           (rendered_raw = nested_value_marker_render(raw_value, substitutor, vars_context, task, host, name))
          return rendered_raw
        end
        return fallback_name_span_render(substitutor, span)
      end
    end

    # Lenient fallback for a bare span whose strict render failed in a class
    # render_bare_name_span does not model: re-render without strict and
    # keep the raw span only for a template failure (#3476).
    private def fallback_name_span_render(substitutor : VarSubstitutor, span : String) : String
      substitutor.substitute(span, output: true)
    rescue e
      raise e unless render_failure?(e)
      span
    end

    # Any non-bare span. Real evaluates it as an expression that can
    # ABORT the whole template run: the errors the span produced are
    # followed by one final "template potentially truncated" error
    # (live-verified p1/p4/p9/p10/p11/p14/p15/p18/p20), the span's own
    # partial output is discarded (p18: earlier pre-rendered markers of
    # the same span vanish from the name, their warning block does not),
    # prior spans' output survives (p14) and later spans are never
    # evaluated (p10/p11). A failure of a referenced variable's OWN
    # single-bare-reference value propagates the same way (c03-class:
    # the value's error carries the value's defining origin), while a
    # multi-part or complex-expression value renders leniently with
    # inline markers and does NOT abort (p6/p17).
    private def render_complex_name_span(span : String, substitutor : VarSubstitutor, vars_context : Hash(String, JSON::Any), task : Task, host : Host, ctx : NameTemplateContext, state : NameTemplateErrorState, depth : Int32, error_origin : VarOrigin?) : {String, Bool}
      err_start = ctx.errors.size
      span_vars = vars_context
      active_substitutor = substitutor
      abort = false

      # Quoted segments are literals, not references - strip them before
      # scanning so `{{ 'badvar' ~ x }}` does not pre-render badvar.
      scan_text = strip_quoted_literals(span)
      scan_text.scan(/[A-Za-z_][A-Za-z0-9_]*/).map(&.[0]).uniq!.each do |ident|
        raw = span_vars[ident]?.try(&.as_s?) || next
        next unless raw.includes?("{{") && !raw.includes?("{%") && !raw.includes?("{#")
        origin = var_origin_for(task, host, ident)
        if single_span_template?(raw)
          inner = VarSubstitutor.whole_span_expression(raw)
          if inner.match(/\A[A-Za-z_][A-Za-z0-9_]*\z/)
            out = marker_render_chunks(raw, active_substitutor, span_vars, task, host, ctx, state, depth + 1, origin || error_origin)
            if out.includes?(state.placeholder_prefix)
              # Real only truncates the name run when the span COMBINES
              # operands with a binary operator, or the failed reference is
              # an inline-conditional CONDITION (truthiness on the failure
              # raises mid-stream); a method-call/filter span
              # (`', '.join(x)`) just splices the value's own error marker
              # in and keeps rendering the rest of the name
              # (felixfontein.acme_certificate: "... for domains
              # << error 1 - 'domains' is undefined >> exist"). The strict
              # re-substitute below would only push the same failure a
              # second time, so the pre-rendered markers are final here.
              if name_span_combines_operands?(span) || conditional_condition_references?(span, ident)
                abort = true
                break
              end
              return {state.markers(err_start...ctx.errors.size), false}
            end
            next
          end
        end
        counter_before = state.counter
        finalized = render_child_context(raw, origin, active_substitutor, span_vars, task, host, state, depth)
        # A referenced SINGLE expression that fails on its own - directly, or
        # through a variable it reads (`a: "{{ b }}"`, `b` failing) - fails the
        # whole span in ansible-core 2.19: `{{ ', '.join(base_list) }}` banners
        # as one `<< error 1 - ... >>` marker, never with the marker text
        # spliced in as the list (which iterates per character). A multi-part
        # value still renders inline (`'x-' ~ v`). Nested contexts number their
        # errors through the same counter, so any error bumps it; the warning
        # blocks were emitted just above.
        if state.counter > counter_before && single_span_template?(raw) &&
           (first_marker = finalized.match(/<< error \d+ - .*? >>/))
          # The banner names the failure ansible's strict evaluation of the
          # value reports (the guard-routed else arm), while the warning
          # block above keeps the lenient render's own message.
          if (strict_msg = strict_value_message(raw, span_vars, host))
            return {"<< error #{counter_before + 1} - #{strict_msg} >>", false}
          end
          return {first_marker[0], false}
        end
        # A single-expression value that rendered cleanly stays the raw
        # template: ansible types it by what it renders to, so `q.src` on a
        # `q` that renders to a list reports "object of type 'list'", where
        # the rendered text swapped in below would be typed 'str'.
        next if state.counter == counter_before && single_span_template?(raw)
        span_vars = span_vars.dup
        span_vars[ident] = JSON::Any.new(finalized)
        active_substitutor = VarSubstitutor.new(vars: span_vars, host_name: host.name)
      end

      unless abort
        begin
          return {active_substitutor.substitute(span, strict: true, output: true), false}
        rescue e : RenderExpressionError
          # Real's task-NAME marker shows the BARE message ("error 1 -
          # 'z' is not in list", probed 2026-10-10) - no "Error rendering
          # template:" prefix for this class.
          ctx.push(e.message.to_s, error_origin || ctx.origin)
          # A condition-evaluation failure truncates the run like any other
          # mid-stream exception (clusterfrak.bind's `if is_aws` condition
          # attribute/undefined misses; live-probed vs 2.19.11).
          abort = true if conditional_condition_failure?(span, e)
        rescue e : UndefinedVariableError
          msg = e.message.to_s
          # Real 2.19.11 prefixes an operator TypeError with "Error
          # rendering template: " in the task-NAME marker but leaves an
          # undefined name bare - the raw message stays the dotted-leaf
          # comparison key either way.
          display = e.is_a?(PlusMinusOperandError) ? e.template_text : msg
          cond_failure = conditional_condition_failure?(span, e)
          # Live-verified vs 2.19.11 (q-probes): whether the span's failure
          # truncates the template run depends on the span's SHAPE, not just
          # the failure:
          # - an undefined reference combined by a binary operator
          #   (`{{ u ~ 'x' }}`, `{{ u + 1 }}`, `{{ u == 'x' }}`,
          #   `{{ u and true }}`) makes the whole expression a terminating
          #   Marker: the error is followed by one "template potentially
          #   truncated" error and the run aborts (later spans never
          #   evaluate);
          # - a failure consumed inline does NOT abort and adds no
          #   truncation: a marker-aware filter's argument
          #   (`{{ x | default(y) }}` -> 'y' is undefined), a plain filter
          #   (`{{ u | upper }}`), an attribute miss (`{{ d.missing }}`),
          #   a list literal (`{{ [u] }}`) - the error marker replaces the
          #   span and rendering continues;
          # - when the failing value is a dotted path's own template value
          #   (`{{ n.a }}` with `a: "{{ nosuch }}"`), the error is the
          #   LEAF's ('nosuch' at its defining site), not the name's - with
          #   an operator present it precedes the truncation error exactly
          #   like a pre-rendered bare-ident value's error does.
          if (leaf = dotted_leaf_failure(span, span_vars, e, task, host))
            ctx.push(display, leaf || error_origin || ctx.origin)
            abort = true if name_span_combines_operands?(span) || cond_failure
          elsif name_span_combines_operands?(span) || cond_failure
            ctx.push(display, error_origin || ctx.origin)
            abort = true
          else
            ctx.push(display, error_origin || ctx.origin)
          end
        rescue e : Krikri::VariableSubstitutor::FilterEngine::FilterFailureError | Krikri::LookupPluginError | Krikri::FilterPluginTemplateError | Krikri::ExpressionFailure
          # A filter plugin's or a lookup's own failure is shown as its bare
          # message, and truncates the run only when the span combines
          # operands (live-verified vs 2.21.6 on the #3476 probes). A
          # conditional span's failure may sit in its condition, which the
          # message alone does not tell apart, so it keeps the prefixed shape.
          message = e.is_a?(Krikri::FilterPluginTemplateError) ? e.raw_message : e.message.to_s
          if !e.is_a?(Krikri::VariableSubstitutor::FilterEngine::ExtractMissError) && conditional_condition_segments(span).empty?
            ctx.push(message, error_origin || ctx.origin)
            abort = true if name_span_combines_operands?(span)
          else
            ctx.push("Error rendering template: #{message}", error_origin || ctx.origin)
            abort = true
          end
        rescue e : VariableSubstitutor::FilterEngine::UnknownFilterError
          msg = e.message.to_s
          detail = UnknownFilter.name_from_detail(msg) || UnknownFilter.name_from_message(msg)
          conditional = conditional_condition_failure?(span, e)
          if detail && !conditional && !msg.starts_with?("Error rendering template:")
            ctx.push(TemplateSyntaxErrorText.wrap(UnknownFilter.detail(detail)), error_origin || ctx.origin)
          elsif detail && conditional
            ctx.push(UnknownFilter.render_wording(detail), error_origin || ctx.origin)
          else
            ctx.push(msg.starts_with?("Error rendering template:") ? msg : "Error rendering template: #{msg}", error_origin || ctx.origin)
          end
          abort = true
        rescue e : VariableSubstitutor::UnknownTestError
          msg = e.message.to_s
          if msg.starts_with?("Error rendering template:")
            ctx.push(msg, error_origin || ctx.origin)
          elsif conditional_condition_failure?(span, e) && (test_name = e.blamed_name)
            ctx.push("Error rendering template: No test named '#{test_name}' found.", error_origin || ctx.origin)
          else
            ctx.push(TemplateSyntaxErrorText.prefixed?(msg) ? msg : TemplateSyntaxErrorText.wrap(msg), error_origin || ctx.origin)
          end
          abort = true
        rescue e : VariableSubstitutor::TemplateSyntaxError
          # Already compiler-worded (or a parse detail straight from the
          # engine with no known translation): it aborts like every
          # compile failure past this span check. The "Error rendering
          # template:" wrap below is ONLY for genuine runtime failures.
          msg = e.message.to_s
          ctx.push(TemplateSyntaxErrorText.prefixed?(msg) ? msg : TemplateSyntaxErrorText.wrap(msg), error_origin || ctx.origin)
          abort = true
        rescue e : KrikriJinja::TemplateError
          failure = e.kind.syntax? ? TemplateSyntaxErrorText.wrap(e.raw_message) : "Error rendering template: #{e.raw_message}"
          ctx.push(failure, error_origin || ctx.origin)
          abort = true
        rescue e
          raise e unless render_failure?(e)
          ctx.push("Error rendering template: #{e.message}", error_origin || ctx.origin)
          abort = true
        end
      end
      if abort
        ctx.push("template potentially truncated", ctx.origin)
        {state.markers(err_start...ctx.errors.size), true}
      else
        {state.markers(err_start...ctx.errors.size), false}
      end
    end

    # A bare reference whose strict render succeeded leniently but whose
    # stored value is itself unrendered template text: render that value
    # chunk-wise as its own context (issue #3526). Returns nil when the
    # value renders cleanly - the caller's strict result stands.
    private def nested_value_marker_render(raw : String, substitutor : VarSubstitutor, vars_context : Hash(String, JSON::Any), task : Task, host : Host, name : String) : String?
      return nil unless raw.includes?("{{") && !raw.includes?("{%") && !raw.includes?("{#")
      child = NameTemplateContext.new
      child.origin = var_origin_for(task, host, name)
      state = NameTemplateErrorState.new
      child_out = marker_render_chunks(raw, substitutor, vars_context, task, host, child, state, 1, nil)
      return nil if child.errors.empty?
      # A runtime filter-plugin failure inside the value splices inline
      # in real (its marker is consumed by the output node, no
      # truncation); every other failure class keeps the child run's
      # own truncation. Drop the trailing truncation error when the
      # child's only failure is a plugin runtime failure.
      if child.errors.size == 2 && child.errors[1][0] == "template potentially truncated" &&
         child.errors[0][0].starts_with?("The filter plugin '")
        child.errors.pop
        child_out = child_out.gsub(state.marker(1), "")
      end
      # The strict substitute for a single-bare-reference chain raises
      # UndefinedVariableError, routed through the caller's own context;
      # a multi-part or single-complex value keeps its own (as here).
      complete_name_context(child, state, child_out)
    end

    # The message strict substitution of a single referenced value raises
    # (nil when it renders cleanly or fails with something other than an
    # undefined name).
    private def strict_value_message(raw : String, vars : Hash(String, JSON::Any), host : Host) : String?
      VarSubstitutor.new(vars: vars, host_name: host.name).substitute(raw, strict: true)
      nil
    rescue e : UndefinedVariableError
      # Same prefix rule as the name-marker path: operator TypeErrors get
      # "Error rendering template: ", undefined names stay bare.
      e.is_a?(PlusMinusOperandError) ? e.template_text : e.message.to_s
    end

    # Whether a span's expression combines operand values with a binary
    # operator - the shape that turns a failed operand into a TERMINATING
    # Marker (see render_complex_name_span for the live-verified probe
    # table). Quoted segments are literals and never combine. `in` is
    # deliberately not probed for (unverified). An inline conditional's
    # condition is a guard, not an operand combined with a failing arm
    # (a condition failure truncates on its own via
    # conditional_condition_failure?; live-verified vs 2.21.6: `{{ a if b
    # is defined and 'k' in b else c }}` warns only 'c' with no
    # truncation when the else arm fails).
    private def name_span_combines_operands?(span : String) : Bool
      scan_text = strip_quoted_literals(span)
      conditional_condition_segments(span).each do |cond|
        scan_text = scan_text.sub(cond, " ") unless cond.empty?
      end
      return true if scan_text.matches?(/~/)
      return true if scan_text.matches?(/(==|!=|<=|>=|<|>|\+|\*|\/|%)/)
      return true if scan_text.matches?(/(^|[\s(])(-)(\s|\d)/)
      return true if scan_text.matches?(/(^|\s)(and|or)(\s|$)/)
      false
    end

    # The condition segments of an inline-conditional span (`a if c else
    # b`) - the text of each top-level `if`...`else` gap, with quoted
    # literals stripped; empty when the span is not a conditional
    # expression (a `... else b if c2 else d` chain yields both `c` and
    # `c2`, since either condition's failure truncates).
    private def conditional_condition_segments(span : String) : Array(String)
      stripped = strip_quoted_literals(span)
      segments = [] of String
      while (m = stripped.match(/(^|\s)if\s/))
        rest = stripped[m.end(0)..]
        cond = (em = rest.match(/(^|\s)else(\s|$)/)) ? rest[0...em.begin(0)] : rest
        segments << cond
        stripped = rest
      end
      segments
    end

    # An inline conditional whose CONDITION evaluation fails aborts the
    # whole template in ansible-core 2.19: raising mid-stream appends one
    # "template potentially truncated" marker after the error markers
    # (live-probed vs 2.19.11: `{{ 'A' if u else 'B' }}`, `{{ 'A' if u }}`,
    # `{{ 'A' if u|bool else 'B' }}`, `{{ ('A' if u else 'B') }}`, a
    # condition attribute miss, a failing pre-rendered condition value and
    # a nested `else 'B' if u2 else 'C'` chain all truncate; the blamed
    # names are matched against the condition segments). The same failure
    # in the NOT-TAKEN else branch becomes the template's value marker
    # without truncation (`{{ 'A' if false else u }}`), and `u is defined`
    # conditions fail nothing at all.
    private def conditional_condition_failure?(span : String, error : Exception) : Bool
      blamed = case error
               when Krikri::UndefinedVariableError, Krikri::RenderExpressionError,
                    VariableSubstitutor::FilterEngine::UnknownFilterError,
                    VariableSubstitutor::UnknownTestError
                 error.blamed_name
               end
      return false unless blamed
      conditional_condition_segments(span).any? do |cond|
        cond.matches?(/\b#{Regex.escape(blamed)}\b/)
      end
    end

    # A pre-rendered variable value that failed while its reference sits
    # in a span's condition segment: the condition's truthiness check on
    # the marker raises, truncating the run exactly like a direct
    # condition failure (clusterfrak.bind shape, live-probed vs 2.19.11).
    private def conditional_condition_references?(span : String, ident : String) : Bool
      conditional_condition_segments(span).any? do |cond|
        cond.matches?(/\b#{Regex.escape(ident)}\b/)
      end
    end

    # The failing undefined value behind a dotted path in a failed span:
    # `{{ n.a }}` with `n: {a: "{{ nosuch }}"}` fails while rendering the
    # LEAF's own value, so the error belongs to that leaf. Returns the
    # leaf's defining origin when a dotted path's leaf value is itself a
    # plain `{{ }}` template whose strict render blames the same name;
    # nil otherwise (attribute misses, non-template leaves - the caller
    # then attributes the error to the span's own origin).
    private def dotted_leaf_failure(span : String, vars_context : Hash(String, JSON::Any), error : UndefinedVariableError, task : Task, host : Host) : VarOrigin?
      scan_text = strip_quoted_literals(span)
      scan_text.scan(/[A-Za-z_][A-Za-z0-9_]*(?:\.[A-Za-z_][A-Za-z0-9_]*)+/).map(&.[0]).uniq!.each do |path_str|
        parts = path_str.split('.')
        node = vars_context[parts[0]]?
        next unless node
        parts[1..].each do |part|
          node = node.as_h?.try(&.[part]?)
          break unless node
        end
        next unless node
        raw = node.as_s?
        next unless raw && raw.includes?("{{") && !raw.includes?("{%") && !raw.includes?("{#")
        begin
          VarSubstitutor.new(vars: vars_context, host_name: host.name).substitute(raw, strict: true)
        rescue err : UndefinedVariableError
          next unless same_undefined_blame?(err, error)
          return dotted_leaf_origin(task, host, parts, vars_context)
        rescue err
          raise err unless render_failure?(err)
          next
        end
      end
      nil
    end

    private def same_undefined_blame?(a : UndefinedVariableError, b : UndefinedVariableError) : Bool
      if (an = a.blamed_name) && (bn = b.blamed_name)
        an == bn
      else
        a.message == b.message
      end
    end

    # The defining position of a dotted path's leaf value (`n.a` inside
    # the play vars / vars file / role file / inventory file that supplies
    # `n`): the layer's own VarOrigin gives the FILE, and the position is
    # the value token of the leaf key in that file - a bare path for
    # whole-file var sources ("n/a"), or any mapping path ending in
    # "vars/n/a" for vars nested under a play's or task's `vars:` section.
    #
    # The base variable is resolved through the same single-variable
    # template chain the bare `when: n` arm follows (template_chain_origin),
    # because ansible tags the LEAF with the position of the source the
    # container was finally rendered FROM: infOpen.rsync-server gates a
    # `file:` task on `rsync_server_paths.dirs.log.path` while the role's
    # default is only `rsync_server_paths: "{{ _rsync_server_paths }}"` and
    # the dict itself comes from an include_vars:-loaded vars file, so real
    # labels the leaf in that vars file (issue #2445).
    private def dotted_leaf_origin(task : Task, host : Host, parts : Array(String), vars : Hash(String, JSON::Any)? = nil) : VarOrigin?
      chain = template_chain_origin(task, host, parts[0], vars || build_vars_context(task, host))
      origin = chain[:origin]
      return nil unless origin.is_a?(FileVarOrigin)
      file = origin.path
      return nil unless File.file?(file)
      map = YamlSourceMap.scan(File.read(file))
      suffix = ([chain[:name]] + parts[1..]).join("/")
      pos = map.at?(suffix) || map.suffix_at?("/vars/#{suffix}")
      return nil unless pos
      FileVarOrigin.new(File.expand_path(file), pos[0], pos[1])
    end

    # A value consisting of exactly one `{{ ... }}` construct (no
    # surrounding literal text) - Ansible's single-expression template
    # shape, which evaluates inline instead of opening a nested context.
    private def single_span_template?(value : String) : Bool
      stripped = value.strip
      return false unless stripped.starts_with?("{{") && stripped.ends_with?("}}")
      stripped.scan(/\{\{/).size == 1 && stripped.scan(/\}\}/).size == 1
    end

    # The raw stored value of a failed span's bare variable reference,
    # when that value is itself plain `{{ }}` template text (no block
    # tags - those route through the full renderer, not chunk-wise) -
    # nil otherwise, so the caller falls back to the collapsed marker.
    private def bare_var_raw_template(span : String, vars_context : Hash(String, JSON::Any)) : String?
      return nil unless (m = span.match(/\A\{\{\s*([A-Za-z_][A-Za-z0-9_]*)\s*\}\}\z/))
      raw = vars_context[m[1]]?
      return nil unless raw && (value = raw.as_s?) && value.includes?("{{")
      return nil if value.includes?("{%") || value.includes?("{#")
      value
    end

    # The raw stored value of a failed span's bare variable reference when
    # that value carries `{%`/`{#` tags - the shape block_marker_render_value
    # exists for. Still requires a `{{ }}` reference inside the value: a
    # tag-only value's collapse is a separate (unaddressed) gap.
    private def block_var_raw_template(span : String, vars_context : Hash(String, JSON::Any)) : String?
      return nil unless (m = span.match(/\A\{\{\s*([A-Za-z_][A-Za-z0-9_]*)\s*\}\}\z/))
      raw = vars_context[m[1]]?
      return nil unless raw && (value = raw.as_s?) && value.includes?("{{")
      return nil unless value.includes?("{%") || value.includes?("{#")
      value
    end

    # Jinja's whitespace-control markers: a `-` or `+` sitting right inside a
    # tag's delimiters (`{{- x }}`, `{% if x -%}`) is not part of the tag -
    # `-` trims the template whitespace just outside that side of it, `+`
    # suppresses the trimming `trim_blocks`/`lstrip_blocks` would otherwise
    # apply. This renderer walks a value chunk-wise, splicing literal text and
    # rendered spans back together, so both must be resolved BEFORE that walk:
    # left in, a `{%-` kept the tag's keyword from being seen (the whole value
    # then collapsed to a single marker, dropping its remaining chunks and
    # every error nested in them - andrewrothstein.docker_cli_plugin, issue
    # #2225), a bare `{{- x }}` took the complex-expression path instead of
    # the bare-reference one, and the literal whitespace real ansible trims
    # survived into the banner (`<< error 2 ... >>-  linux-` where real prints
    # `<< error 2 ... >>-linux-`).
    private def strip_jinja_whitespace_control(text : String) : String
      return text unless text.includes?("{{") || text.includes?("{%") || text.includes?("{#")
      String.build do |io|
        pos = 0
        pending_lstrip = false
        while pos < text.size
          marks = [text.index("{{", pos), text.index("{%", pos), text.index("{#", pos)].compact
          break if marks.empty?
          at = marks.min
          delim = text[at, 2]
          close_delim = delim == "{{" ? "}}" : (delim == "{%" ? "%}" : "#}")
          close = text.index(close_delim, at + 2)
          break unless close
          literal = text[pos...at]
          literal = literal.lstrip if pending_lstrip
          literal = literal.rstrip if whitespace_control_char?(text[at + 2]?)
          io << literal
          content = text[(at + 2)...close]
          content = content[1..] if whitespace_control_char?(content[0]?)
          content = content[0..-2] if whitespace_control_char?(content[-1]?)
          io << delim << content << close_delim
          pending_lstrip = text[close - 1]? == '-'
          pos = close + 2
        end
        if pos < text.size
          tail = text[pos..]
          io << (pending_lstrip ? tail.lstrip : tail)
        end
      end
    end

    private def whitespace_control_char?(char : Char?) : Bool
      char == '-' || char == '+'
    end

    # A `{%`/`{#`-bearing variable value, rendered with the same marker
    # behavior ansible's name templating applies to it (andrewrothstein.openjdk,
    # issue #419): literals and `{{ }}` spans render chunk-wise exactly like
    # any multi-part value, `{% if %}`/`{% elif %}`/`{% else %}` branches are
    # decided against the live vars, and a failure inside the value truncates
    # THAT run at the failure point - the partial output before it survives,
    # the failing condition's error plus one "template potentially truncated"
    # error carry the value's DEFINING site as their origin (live-verified
    # 2.19.11: the warning block names vars/main.yml, not the task), and the
    # marker text is spliced into the enclosing name leniently (the name's
    # own trailing literals survive, no truncation of its own). Constructs
    # this segmented renderer cannot decide (`{% for %}`, `{% set %}`, ...)
    # return nil so the caller keeps the collapsed single marker rather than
    # guessing at branch structure it cannot see.
    private def block_marker_render_value(text : String, substitutor : VarSubstitutor, vars_context : Hash(String, JSON::Any), task : Task, host : Host, ctx : NameTemplateContext, state : NameTemplateErrorState, depth : Int32) : String?
      text = strip_jinja_whitespace_control(text)
      pieces = [] of String
      # Branch frames `{emitting, ever_taken, seen_else}`: a frame's
      # content renders only while every enclosing frame still emits, and
      # a condition is evaluated only where its outcome can still matter.
      frames = [] of {Bool, Bool, Bool}
      pos = 0
      while pos < text.size
        marks = [text.index("{{", pos), text.index("{%", pos), text.index("{#", pos)].compact
        break if marks.empty?
        at = marks.min
        if at > pos && frames.all?(&.[0])
          errors_before = ctx.errors.size
          pieces << marker_render_chunks(text[pos...at], substitutor, vars_context, task, host, ctx, state, depth, nil)
          return pieces.join if block_run_truncated?(ctx, errors_before)
        end
        case text[at, 2]
        when "{{"
          stop = text.index("}}", at) || return nil
          span = text[at..stop + 1]
          return nil if span.includes?("{%") || span.includes?("{#")
          if frames.all?(&.[0])
            errors_before = ctx.errors.size
            pieces << marker_render_chunks(span, substitutor, vars_context, task, host, ctx, state, depth, nil)
            return pieces.join if block_run_truncated?(ctx, errors_before)
          end
          pos = stop + 2
        when "{#"
          stop = text.index("#}", at) || return nil
          pos = stop + 2
        else # "{%"
          stop = text.index("%}", at) || return nil
          # Any whitespace-control marker was already resolved into the text
          # above, so the keyword starts the tag content (issue #2225: a
          # `{%- if x %}` value used to fall through this scan and collapse
          # to a single marker).
          tag = text[(at + 2)...stop].strip
          keyword = tag[/\A[A-Za-z_]+/]?.to_s
          case keyword
          when "if", "elif"
            cond = tag[keyword.size..].strip
            return nil if cond.empty?
            if keyword == "if"
              taken = false
              if frames.all?(&.[0])
                case block_tag_condition(cond, vars_context, ctx, state, pieces)
                when BlockTagVerdict::Aborted     then return pieces.join
                when BlockTagVerdict::Undecidable then return nil
                when BlockTagVerdict::Taken       then taken = true
                end
              end
              frames << {taken, taken, false}
            else
              frame = frames.last? || return nil
              return nil if frame[2]
              parent_active = frames[0...-1].all?(&.[0])
              if parent_active && !frame[1]
                case block_tag_condition(cond, vars_context, ctx, state, pieces)
                when BlockTagVerdict::Aborted     then return pieces.join
                when BlockTagVerdict::Undecidable then return nil
                when BlockTagVerdict::Taken       then frames[-1] = {true, true, false}
                end
              elsif parent_active
                frames[-1] = {false, frame[1], false}
              end
            end
          when "else"
            frame = frames.last? || return nil
            return nil if frame[2]
            frames[-1] = {frames[0...-1].all?(&.[0]) && !frame[1], true, true}
          when "endif"
            return nil unless frames.pop?
          else
            return nil
          end
          pos = stop + 2
        end
      end
      if pos < text.size && frames.all?(&.[0])
        errors_before = ctx.errors.size
        pieces << marker_render_chunks(text[pos..], substitutor, vars_context, task, host, ctx, state, depth, nil)
        return pieces.join if block_run_truncated?(ctx, errors_before)
      end
      pieces.join
    end

    # The outcome of a `{% if %}`/`{% elif %}` condition: decided either
    # way, aborted (an undefined consumption - the run-aborting error
    # ansible reports, 'x' is undefined, already pushed with its
    # truncation marker), or undecidable (an evaluator gap - the caller
    # keeps today's collapsed marker rather than rendering a branch it
    # guessed at).
    private enum BlockTagVerdict
      Taken
      NotTaken
      Aborted
      Undecidable
    end

    private def block_tag_condition(cond : String, vars_context : Hash(String, JSON::Any), ctx : NameTemplateContext, state : NameTemplateErrorState, pieces : Array(String)) : BlockTagVerdict
      # An unknown filter/test name in an if condition is a soft-frame
      # RENDER failure in real (issue #3526): the condition's error plus
      # the truncation marker, aborting the run.
      begin
        VariableSubstitutor::JinjaRenderer.new(vars_context).render_strict!("{{ #{cond} }}")
      rescue e : VariableSubstitutor::FilterEngine::UnknownFilterError
        unless e.is_a?(VariableSubstitutor::FilterEngine::FilterFailureError)
          msg = e.message.to_s
          err_start = ctx.errors.size
          detail = UnknownFilter.name_from_detail(msg)
          wording = msg.starts_with?("Error rendering template:") ? msg : (detail ? "Error rendering template: No filter named '#{detail}' found." : "Error rendering template: #{msg}")
          ctx.push(wording, ctx.origin)
          ctx.push("template potentially truncated", ctx.origin)
          pieces << state.markers(err_start...ctx.errors.size)
          return BlockTagVerdict::Aborted
        end
      rescue e : VariableSubstitutor::UnknownTestError
        msg = e.message.to_s
        err_start = ctx.errors.size
        wording = msg.starts_with?("Error rendering template:") ? msg : "Error rendering template: #{msg.sub(/\.\z/, "")} found."
        ctx.push(wording, ctx.origin)
        ctx.push("template potentially truncated", ctx.origin)
        pieces << state.markers(err_start...ctx.errors.size)
        return BlockTagVerdict::Aborted
      rescue e
        raise e unless render_failure?(e)
        nil
      end
      if probe = Krikri.strict_undefined_probe_message(cond, vars_context)
        err_start = ctx.errors.size
        ctx.push(probe, ctx.origin)
        ctx.push("template potentially truncated", ctx.origin)
        pieces << state.markers(err_start...ctx.errors.size)
        return BlockTagVerdict::Aborted
      end
      begin
        ConditionalEvaluator.evaluate(cond, vars_context) ? BlockTagVerdict::Taken : BlockTagVerdict::NotTaken
      rescue e
        raise e unless conditional_failure?(e)
        BlockTagVerdict::Undecidable
      end
    end

    # Whether the chunk rendered since *errors_before* aborted the run -
    # an aborting complex span pushes its own "template potentially
    # truncated" error into this context; a bare span's inline marker does
    # not abort and must not stop the run.
    private def block_run_truncated?(ctx : NameTemplateContext, errors_before : Int32) : Bool
      ctx.errors.size > errors_before &&
        ctx.errors[errors_before..].any? { |err| err[0] == "template potentially truncated" }
    end

    # The old lenient whole-name substitution - still used when the
    # marker render cannot decide a block-tagged name (see
    # name_template_with_blocks).
    private def lenient_task_name(task : Task, host : Host) : String
      vars_context = build_vars_context(task, host)
      # output: true - same final-display reasoning as
      # render_bare_name_span: containers in the banner render as
      # Python repr, matching Ansible.
      VarSubstitutor.new(vars: vars_context, host_name: host.name).substitute(task.name, output: true)
    rescue e
      raise e unless render_failure?(e)
      task.name
    end

    # A name carrying `{%`/`{#` tags (issue #3526): one whole template
    # to ansible too, so a compile failure replaces it wholesale and a
    # render failure truncates at the failure point. The segmented
    # marker render decides what it can (if chains, comments, `{{ }}`
    # spans); anything it cannot (`{% for %}`, `{% set %}` ...) falls
    # back to the lenient whole-name substitution, which renders those
    # correctly and carries no error in the cases real reports none.
    private def name_template_with_blocks(task : Task, host : Host) : String
      vars_context = build_vars_context(task, host, include_legacy_ssh_aliases: false)
      substitutor = VarSubstitutor.new(vars: vars_context, host_name: host.name)
      state = NameTemplateErrorState.new
      top = NameTemplateContext.new
      top.origin = name_value_origin(task)
      if (compile_msg = name_template_compile_error(task.name, vars_context))
        idx = top.push(compile_msg, top.origin)
        return complete_name_context(top, state, state.marker(idx))
      end
      VarSubstitutor.set_current_task_param(task.source_file, task.source_line, "name", task.name)
      begin
        rendered = block_marker_render_value(task.name, substitutor, vars_context, task, host, top, state, 0)
      ensure
        VarSubstitutor.pop_current_task_param
      end
      return lenient_task_name(task, host) if rendered.nil?
      complete_name_context(top, state, rendered)
    rescue e
      raise e unless render_failure?(e)
      task.name
    end

    # The compile failure of *text* as a whole template, in ansible's
    # wording, or nil when it compiles. Jinja parses the template
    # first (a parse failure outranks every filter-name failure) and
    # resolves every non-soft-frame filter/test name at compile time.
    # Decided by exception TYPE: the park `{%`-only texts the engine
    # parser refuses raise KrikriJinja::TemplateError from the parse;
    # unknown names on the render probes raise the unknown-name
    # exceptions; a runtime plugin failure (a FilterFailureError)
    # returns nil because it is not a compile failure at all.
    private def name_template_compile_error(text : String, vars_context : Hash(String, JSON::Any)) : String?
      plain = strip_jinja_whitespace_control(text)
      node = begin
        KrikriJinja::Parser.parse(plain, KrikriJinja::LexerOptions.new(trim_blocks: true, lstrip_blocks: false, verbatim_expression_strings: true))
      rescue e : KrikriJinja::TemplateError
        return e.kind.syntax? ? TemplateSyntaxErrorText.wrap(e.raw_message) : nil
      end
      # Only compile-frame names fail compilation; a name in a soft
      # frame (if branch, conditional) is a render-time failure real
      # reports mid-stream, so it stays with the chunk render. The
      # engine render probe below is reached only when every name the
      # compile collector holds is known - an unknown compile-frame
      # name outranks a soft-frame one the probe would trip first.
      compile_filters = PythonFilterRunner.collect_compile_time_filter_calls(node)
      if (unknown = compile_filters.find { |(fname, _line)| !VariableSubstitutor::JinjaRenderer.known_filter?(fname) })
        return TemplateSyntaxErrorText.wrap("No filter named '#{unknown[0]}'.")
      end
      compile_tests = name_template_compile_time_test_names(plain)
      if (unknown_test = compile_tests.find { |tname| !VariableSubstitutor::JinjaRenderer.known_test?(tname) })
        return TemplateSyntaxErrorText.wrap("No test named '#{unknown_test}'.")
      end
      # A role-local filter may still resolve a name the engine does
      # not know yet, and only the direct names of THIS template fail
      # its compile - a referenced variable's own failing value is
      # that value's compile, handled chunk-wise below. The last-chance
      # plugin load is the strict path's retry; the probe here renders
      # only the direct filter names, never variable values.
      if (unknown = direct_unknown_filter_name(plain, vars_context))
        return TemplateSyntaxErrorText.wrap("No filter named '#{unknown}'.")
      end
      nil
    end

    # The first compile-frame filter name of *text* itself (not of any
    # variable it references) that no plugin resolves - nil when every
    # direct name resolves. Scan side-effect free: names are matched
    # against the registered set, then the role-local loader gets its
    # one chance per name (the same load the strict render performs).
    private def direct_unknown_filter_name(text : String, vars_context : Hash(String, JSON::Any)) : String?
      node = begin
        KrikriJinja::Parser.parse(text, KrikriJinja::LexerOptions.new(trim_blocks: true, lstrip_blocks: false, verbatim_expression_strings: true))
      rescue KrikriJinja::TemplateError
        return nil
      end
      PythonFilterRunner.collect_compile_time_filter_calls(node).each do |(fname, _line)|
        next if VariableSubstitutor::JinjaRenderer.known_filter?(fname)
        return fname unless UnknownFilter.ensure_shared_python_filter(fname, vars_context)
        return nil if VariableSubstitutor::JinjaRenderer.known_filter?(fname)
      end
      nil
    end

    # The `is <test>` names a template resolves at COMPILE time: every
    # test name outside a conditional expression (a soft frame defers
    # it to a render failure real words with the "found." suffix).
    # Parsed from the engine AST, so names inside string literals and
    # dead `{% if %}` branches keep Jinja's frame rule.
    private def name_template_compile_time_test_names(text : String) : Array(String)
      node = begin
        KrikriJinja::Parser.parse(text, KrikriJinja::LexerOptions.new(trim_blocks: true, lstrip_blocks: false, verbatim_expression_strings: true))
      rescue KrikriJinja::TemplateError
        return [] of String
      end
      names = [] of String
      collect_compile_time_test_names(node, false, names)
      names
    end

    private def collect_compile_time_test_names(node : KrikriJinja::Nodes::Node, soft : Bool, names : Array(String)) : Nil
      case node
      when KrikriJinja::Nodes::TemplateNode
        node.body.each { |child| collect_compile_time_test_names(child, soft, names) }
      when KrikriJinja::Nodes::OutputNode
        collect_compile_time_test_names_expr(node.expr, soft, names)
      when KrikriJinja::Nodes::IfNode
        # An if frame is soft for its test, branches and else body.
        node.branches.each { |(_, body)| body.each { |child| collect_compile_time_test_names(child, true, names) } }
        node.orelse.try(&.each { |child| collect_compile_time_test_names(child, true, names) })
        node.branches.each { |(cond, _)| collect_compile_time_test_names_expr(cond, true, names) }
      when KrikriJinja::Nodes::ForNode
        collect_compile_time_test_names_expr(node.iter, soft, names)
        collect_compile_time_test_names_expr(node.test, false, names) if node.test
        node.body.each { |child| collect_compile_time_test_names(child, false, names) }
        node.orelse.try(&.each { |child| collect_compile_time_test_names(child, false, names) })
      else
        # Other block constructs build inner (hard) frames; their bodies
        # and headers re-enter through the generic walk in the expr
        # collector via the node walkers below.
        collect_compile_time_test_names_generic(node, names)
      end
    end

    private def collect_compile_time_test_names_generic(node : KrikriJinja::Nodes::Node, names : Array(String)) : Nil
      case node
      when KrikriJinja::Nodes::SetNode
        collect_compile_time_test_names_expr(node.expr, false, names) if node.expr
        node.body.try(&.each { |child| collect_compile_time_test_names(child, false, names) })
      when KrikriJinja::Nodes::FilterBlockNode
        collect_compile_time_test_names_expr(node.filter, false, names)
        node.body.each { |child| collect_compile_time_test_names(child, false, names) }
      when KrikriJinja::Nodes::BlockNode
        node.body.each { |child| collect_compile_time_test_names(child, false, names) }
      when KrikriJinja::Nodes::MacroNode
        node.body.each { |child| collect_compile_time_test_names(child, false, names) }
      when KrikriJinja::Nodes::CallNode
        collect_compile_time_test_names_expr(node.macro_expr, false, names)
        node.body.try(&.each { |child| collect_compile_time_test_names(child, false, names) })
      when KrikriJinja::Nodes::WithNode
        node.bindings.each { |(_, value)| collect_compile_time_test_names_expr(value, false, names) }
        node.body.each { |child| collect_compile_time_test_names(child, false, names) }
      end
    end

    private def collect_compile_time_test_names_expr(expr : KrikriJinja::Nodes::ExprNode?, soft : Bool, names : Array(String)) : Nil
      return unless expr
      return if soft
      case expr
      when KrikriJinja::Nodes::CondExprNode
        nil
      when KrikriJinja::Nodes::TestNode
        names << expr.name
        collect_compile_time_test_names_expr(expr.target, false, names)
        expr.args.each { |arg| collect_compile_time_test_names_expr(arg, false, names) }
        expr.kwargs.each { |(_, value)| collect_compile_time_test_names_expr(value, false, names) }
      when KrikriJinja::Nodes::FilterNode
        collect_compile_time_test_names_expr(expr.target, false, names)
        expr.args.each { |arg| collect_compile_time_test_names_expr(arg, false, names) }
        expr.kwargs.each { |(_, value)| collect_compile_time_test_names_expr(value, false, names) }
      when KrikriJinja::Nodes::BinOpNode
        collect_compile_time_test_names_expr(expr.left, false, names)
        collect_compile_time_test_names_expr(expr.right, false, names)
      when KrikriJinja::Nodes::UnaryOpNode
        collect_compile_time_test_names_expr(expr.operand, false, names)
      when KrikriJinja::Nodes::CompareNode
        collect_compile_time_test_names_expr(expr.left, false, names)
        expr.comparators.each { |operand| collect_compile_time_test_names_expr(operand, false, names) }
      when KrikriJinja::Nodes::GetattrNode
        collect_compile_time_test_names_expr(expr.obj, false, names)
      when KrikriJinja::Nodes::GetitemNode
        collect_compile_time_test_names_expr(expr.obj, false, names)
        collect_compile_time_test_names_expr(expr.key, false, names)
      when KrikriJinja::Nodes::SliceNode
        collect_compile_time_test_names_expr(expr.obj, false, names)
        collect_compile_time_test_names_expr(expr.start, false, names)
        collect_compile_time_test_names_expr(expr.stop, false, names)
        collect_compile_time_test_names_expr(expr.step, false, names)
      when KrikriJinja::Nodes::ListExprNode, KrikriJinja::Nodes::TupleExprNode
        expr.items.each { |item| collect_compile_time_test_names_expr(item, false, names) }
      when KrikriJinja::Nodes::DictExprNode
        expr.keys.each { |key| collect_compile_time_test_names_expr(key, false, names) }
        expr.values.each { |value| collect_compile_time_test_names_expr(value, false, names) }
      when KrikriJinja::Nodes::CallExprNode
        collect_compile_time_test_names_expr(expr.func, false, names)
        expr.args.each { |arg| collect_compile_time_test_names_expr(arg, false, names) }
        expr.kwargs.each { |(_, value)| collect_compile_time_test_names_expr(value, false, names) }
      when KrikriJinja::Nodes::ConcatNode
        expr.parts.each { |part| collect_compile_time_test_names_expr(part, false, names) }
      end
    end

    # A context's exit: number its collected errors from the shared
    # counter, turn the placeholder markers it embedded into final
    # `<< error N - ... >>` text, emit its warning blocks (one per
    # consecutive run of same-origin errors), and return the finalized
    # string for splicing.
    private def complete_name_context(ctx : NameTemplateContext, state : NameTemplateErrorState, rendered : String) : String
      return rendered if ctx.errors.empty?

      numbers = state.take(ctx.errors.size)
      finalized = rendered.gsub(/#{Regex.escape(state.placeholder_prefix)}(\d+)#{Regex.escape(NameTemplateErrorState::PLACEHOLDER_SUFFIX)}/) do |match|
        idx = $1.to_i
        msg = ctx.errors[idx]?.try(&.[0]) || match
        "<< error #{numbers[idx]? || idx + 1} - #{msg} >>"
      end

      # Group consecutive same-origin errors into one block (verified:
      # two errors from one defining file share a block; an intervening
      # error from another file splits it).
      group_start = 0
      while group_start < ctx.errors.size
        group_origin = ctx.errors[group_start][1]
        group_end = group_start
        while group_end + 1 < ctx.errors.size &&
              ctx.errors[group_end + 1][1].try(&.group_key) == group_origin.try(&.group_key)
          group_end += 1
        end

        block = String.build do |io|
          count = group_end - group_start + 1
          io << "[WARNING]: Encountered #{count} template error#{count == 1 ? "" : "s"}.\n"
          (group_start..group_end).each do |i|
            io << "error #{numbers[i]} - #{ctx.errors[i][0]}\n"
          end
          if origin = group_origin
            io << var_origin_block(origin)
          end
          io << "\n"
        end
        STDERR.puts block if @@name_warning_seen.add?(block)

        group_start = group_end + 1
      end

      finalized
    end

    # The `Origin: ...` + excerpt section of a warning block, in real's
    # three shapes (see VarOrigin).
    private def var_origin_block(origin : VarOrigin) : String
      case origin
      when FileVarOrigin
        return line_origin_block(origin.path, origin.line) if origin.column <= 0
        return "Origin: #{File.expand_path(origin.path)}:#{origin.line}:#{origin.column}\n\n" unless File.file?(origin.path)
        lines = File.read_lines(origin.path)
        origin_context_block(origin.path, lines, origin.line, origin.column)
      when TextVarOrigin
        "Origin: #{origin.label}\n\n#{origin.text}\n"
      else
        ""
      end
    end

    # Inventory-shaped origin: `Origin: <file>:<line>` with the usual
    # 2-context-line excerpt but a full-line caret RUN instead of a
    # positioned caret (live-verified 2.19.11).
    private def line_origin_block(path : String, line_num : Int) : String
      lines = File.file?(path) ? File.read_lines(path) : [] of String
      String.build do |io|
        io << "Origin: " << File.expand_path(path) << ":" << line_num << "\n"
        io << "\n"

        label_width = line_num.to_s.size
        start_idx = Math.max(0, (line_num - 1) - 2)
        (start_idx..(line_num - 1)).each do |idx|
          line = lines[idx]?.to_s.chomp.gsub('\t', ' ')
          io << (idx + 1).to_s.rjust(label_width) << (line.empty? ? "" : " ") << line << "\n"
        end
        content = lines[line_num - 1]?.to_s.chomp.gsub('\t', ' ')
        io << " " * (label_width + 1) << "^" * content.size << "\n"
      end
    end

    # The name value's own origin: the task's own source file (role tasks
    # files and include_tasks: targets included - real points there, NOT
    # at the playbook), located by scanning for the task's `- name:` line
    # (same approach as task_arg_error_context), with the origin column
    # at the name VALUE's first character - real points at the value
    # token itself (quote included), not the `name:` key.
    private def name_value_origin(task : Task) : VarOrigin?
      path = task.source_file || @playbook_file
      return nil unless path && File.file?(path)

      lines = File.read_lines(path)
      located = locate_name_line(lines, task)
      return nil unless located
      name_idx, _key_col = located

      column = 1
      if (name_key = lines[name_idx].index("name:"))
        rest = lines[name_idx][(name_key + 5)..]
        column = name_key + 5 + (rest.size - rest.lstrip.size) + 1
      end
      FileVarOrigin.new(File.expand_path(path), name_idx + 1, column)
    end

    # The `myrole : ` banner prefix lives with task_role_prefix
    # (executor_blocks_includes.cr), including the include_role:
    # no-prefix exception. Marks a local async job's config as
    # sidecar-carrying (see AsyncJobs.mark_sidecar_config); a
    # non-object config passes through unchanged.
    private def async_config_with_marker(config_json : String) : String
      parsed = JSON.parse(config_json)
      if hash = parsed.as_h?
        hash["_ansible_async"] = JSON::Any.new(true)
        return parsed.to_json
      end
      config_json
    rescue JSON::ParseException
      config_json
    end

    # Shared async poll loop for the local and remote paths (issue #3475):
    # both slept poll.seconds per tick, printed a POLL line for every
    # unfinished tick, printed the outcome and returned a wrapped result on
    # finish, and synthesized a timeout past the async: deadline - with
    # the wording, ordering and deadline break duplicated in both, so the
    # two could drift. The paths differ only in how a tick's status is read
    # (local file vs an ssh cat) and how a finished/timeout result is
    # built, so those arrive as blocks: the reader yields the finished
    # status (or nil while still running), the finisher turns it into the
    # returned result, and the timeout builder synthesizes after deadline.
    private def poll_async_job(host_name : String, jid : String, poll : Int32, async_seconds : Int32, no_log : Bool, reader : Proc(JSON::Any?), on_finished : Proc(JSON::Any, JSON::Any), build_timeout : Proc(JSON::Any)) : JSON::Any
      deadline = Time.instant + async_seconds.seconds
      loop do
        sleep poll.seconds
        if status = reader.call
          print_async_outcome(host_name, jid, async_job_failed?(status), no_log)
          return on_finished.call(status)
        end
        # ansible-playbook's async_status poll loop prints a POLL line for
        # every tick that finds the job still running, so the ticks are
        # visible while a long async task runs.
        puts "ASYNC POLL on #{host_name}: jid=#{jid} started=True finished=False"
        break if Time.instant >= deadline
      end
      print_async_outcome(host_name, jid, true, no_log)
      build_timeout.call
    end

    private def execute_async(task : Task, exec_host : Host, config_json : String, vars : Hash(String, JSON::Any), substitutor : VarSubstitutor? = nil, substituted_become_user : String? = nil, context_first : Bool = false) : JSON::Any
      config_json = async_config_with_marker(config_json)
      # Same decision execute_plugin makes (issue #677: the host NAME is
      # never a local-connection vote - an inventory-defined localhost is
      # a plain ssh target), so async dispatch cannot disagree with the
      # synchronous path about where the same task runs.
      is_local = PluginManager.local_connection?(exec_host, vars, context_first: context_first)
      unless is_local
        return execute_remote_async(task, exec_host, config_json, vars, substitutor, substituted_become_user)
      end

      become = false
      become_user = nil
      become_resolved = begin
        substitutor && resolve_task_become(task, exec_host, vars, substitutor)
      rescue ex : UndefinedVariableError
        return keyword_failure_json(ex, task)
      end
      if become_resolved
        become = true
        candidate = substituted_become_user
        become_user = (candidate.nil? || candidate.empty?) ? "root" : candidate
        unless PluginManager.valid_become_user?(become_user)
          return JSON.parse({
            "changed" => false,
            "failed"  => true,
            "msg"     => "become_user #{become_user.inspect} is not a valid username",
          }.to_json)
        end
      end

      config_json = AsyncJobs.mark_sidecar_config(config_json)
      no_log = resolve_task_no_log(task, vars)
      jid = AsyncJobs.generate_jid
      local_become = PluginManager.become_needed?(become, become_user, PluginManager.local_username)
      if local_become
        return execute_local_become_async(task, exec_host, config_json, vars, jid, no_log, become_user, substitutor)
      end

      AsyncJobs.write_status(jid, JSON.parse({
        "started"        => true,
        "finished"       => false,
        "ansible_job_id" => jid,
      }.to_json))
      # The config carries full module params (potentially secrets) - the
      # job files live under a predictable shared path, so 0600 from the
      # moment of creation (a create-then-chmod leaves the params sitting
      # on disk world-readable in the window between; same pattern as
      # AsyncJobs.write_status, which likewise writes the status file
      # 0600 itself).
      AsyncJobs.write_config(jid, config_json)

      executable = Process.executable_path || File.join(Dir.current, "krikri-playbook")
      # The async: budget goes along so the job process enforces it on its
      # own: ansible's async_wrapper kills a job that outlives async:
      # whether or not anyone polls it, and a poll:0 job here has no
      # controller-side poll loop left to do that (issue #1899).
      Process.new(
        executable,
        ["__async_run", task.module_name, AsyncJobs.config_path(jid), AsyncJobs.status_path(jid), (task.async_seconds || 0).to_s],
        input: Process::Redirect::Close,
        output: Process::Redirect::Close,
        error: Process::Redirect::Close
      )

      # ansible's own DEFAULT_POLL_INTERVAL (15s, or whatever
      # ANSIBLE_POLL_INTERVAL/[defaults] poll_interval sets) - see
      # AnsibleConfig.poll_interval for why the tick time has to be that
      # value and not a local constant.
      poll = task.poll_seconds || AnsibleConfig.poll_interval
      if poll <= 0 || (task.async_seconds || 0) < 0
        # ansible-core 2.19.11's fire-and-forget registered shape
        # (live-verified by dumping the registered var keys AND values):
        # failed, started, finished, ansible_job_id, results_file,
        # changed - booleans (failed: false, started: true,
        # finished: false, changed: true), NO "msg" (Ansible's own
        # async_wrapper end() dict carries none; the old "Job started:
        # <jid>" msg key is not something Ansible's LOCAL shape produces).
        # Ansible's registered result also carries ansible_facts + warnings
        # from interpreter discovery on that first module contact; the
        # caller stamps them (issue #2680).
        return JSON.parse({
          "failed"         => false,
          "started"        => true,
          "finished"       => false,
          "ansible_job_id" => jid,
          "results_file"   => AsyncJobs.status_path(jid),
          "changed"        => true,
        }.to_json)
      end

      poll_async_job(exec_host.name, jid, poll, (task.async_seconds || raise "BUG: async_seconds missing"), no_log,
        reader: -> {
          status = AsyncJobs.read_status(jid)
          (status && AsyncJobs.finished?(status)) ? status : nil
        },
        on_finished: ->(status : JSON::Any) {
          wrapped = async_status_wrapped_result(jid, status)
          AsyncJobs.cleanup(jid)
          wrapped
        },
        build_timeout: -> {
          # On a local connection ansible's poll loop burns its async budget at
          # the same instant async_wrapper's own timer would fire, and the
          # controller's read wins that race: the last poll still sees the launch
          # stub, so ansible's task_executor synthesizes a failure around a result
          # it never parsed. That is why 2.21 words a local timeout "async task
          # produced unparsable results" (live-verified: `async: 2, poll: 1`); the
          # synthesis has no ErrorSummary behind it, so the registered result
          # nests the last poll under async_result, carries no exception key and
          # the callback prints no [ERROR] block.
          JSON.parse({
            "failed"       => true,
            "changed"      => false,
            "msg"          => "async task produced unparsable results",
            "async_result" => {
              "started"        => true,
              "finished"       => false,
              "stdout"         => "",
              "stderr"         => "",
              "stdout_lines"   => [] of String,
              "stderr_lines"   => [] of String,
              "ansible_job_id" => jid,
              "results_file"   => AsyncJobs.status_path(jid),
              "changed"        => false,
              "failed"         => false,
              "warnings"       => [] of String,
              "deprecations"   => [] of String,
            },
            "_ansible_no_exception_backfill" => true,
          }.to_json)
        })
    end

    # Local-connection async under become. Ansible runs async_wrapper
    # through the local connection's become escalation, so ~/.ansible_async
    # is the become user's home, and a later async_status task (also run as
    # the become user) reads the same directory. The launch, poll read and
    # cleanup therefore all run through the become wrapper as that user.
    private def execute_local_become_async(task : Task, exec_host : Host, config_json : String, vars : Hash(String, JSON::Any),
                                           jid : String, no_log : Bool, become_user : String?,
                                           substitutor : VarSubstitutor?) : JSON::Any
      become_pw = Passwords.become(vars, exec_host)
      become_flags = resolve_task_become_flags(task, exec_host, vars, substitutor)
      become_method = resolve_task_become_method(task, exec_host, vars, substitutor)
      runner = ->(command : Array(String), input : String) do
        PluginManager.run_local_command(command, input, become: true, become_user: become_user,
          become_password: become_pw, become_flags: become_flags, become_method: become_method)
      end
      executable = Process.executable_path || File.join(Dir.current, "krikri-playbook")
      limit = task.async_seconds || 0
      launch = build_local_become_async_launch(jid, config_json, executable, task.module_name, limit)
      launched = runner.call(["/bin/sh", "-s"], launch)
      if launched[0] != 0
        return JSON.parse({
          "changed" => false,
          "failed"  => true,
          "msg"     => "local async launch failed: #{launched[2].strip}",
        }.to_json)
      end
      dir = launched[1].lines.find(&.starts_with?(ASYNC_DIR_MARKER)).try(&.lchop(ASYNC_DIR_MARKER).strip)
      status_path = dir ? AsyncJobs.join_path(dir, jid) : AsyncJobs.status_path(jid)
      results_file = status_path
      poll = task.poll_seconds || AnsibleConfig.poll_interval
      if poll <= 0 || (task.async_seconds || 0) < 0
        return JSON.parse({
          "failed"         => false,
          "started"        => true,
          "finished"       => false,
          "ansible_job_id" => jid,
          "results_file"   => results_file,
          "changed"        => true,
        }.to_json)
      end
      poll_async_job(exec_host.name, jid, poll, (task.async_seconds || raise "BUG: async_seconds missing"), no_log,
        reader: -> {
          check = runner.call(["/bin/cat", status_path], "")
          output = check[1].strip
          status = parse_async_status(output) if output.size > 0
          (status && AsyncJobs.finished?(status)) ? status : nil
        },
        on_finished: ->(status : JSON::Any) {
          wrapped = async_status_wrapped_result(jid, status, results_file)
          cleanup = AsyncJobs.cleanup_paths(jid, dir || AsyncJobs.dir)
          runner.call(["/bin/rm", "-f", "--"] + cleanup, "")
          wrapped
        },
        build_timeout: -> {
          JSON.parse({
            "failed"       => true,
            "changed"      => false,
            "msg"          => "async task produced unparsable results",
            "async_result" => {
              "started"        => true,
              "finished"       => false,
              "stdout"         => "",
              "stderr"         => "",
              "stdout_lines"   => [] of String,
              "stderr_lines"   => [] of String,
              "ansible_job_id" => jid,
              "results_file"   => results_file,
              "changed"        => false,
              "failed"         => false,
              "warnings"       => [] of String,
              "deprecations"   => [] of String,
            },
            "_ansible_no_exception_backfill" => true,
          }.to_json)
        })
    end

    private def build_local_become_async_launch(jid : String, config_json : String, executable : String,
                                                module_name : String, limit : Int32) : String
      dir_setup = if configured = AsyncJobs.configured_dir
                    if configured == "~"
                      %(dir="$HOME")
                    elsif configured.starts_with?("~/")
                      %(dir="$HOME"/#{Shell.quote_arg(configured.lchop("~/"))})
                    elsif configured.starts_with?('~')
                      %(dir=#{Shell.quote_arg(AsyncJobs.expand_home(configured))})
                    else
                      %(dir=#{Shell.quote_arg(configured)})
                    end
                  else
                    %(dir="$HOME/.ansible_async")
                  end
      encoded = Base64.strict_encode(config_json)
      stub = {"started" => true, "finished" => false, "ansible_job_id" => jid}.to_json
      <<-SCRIPT
        #{dir_setup}
        mkdir -p "$dir"
        printf '#{ASYNC_DIR_MARKER}%s\\n' "$dir"
        ( umask 077; printf '%s\\n' '#{stub}' > "$dir/#{jid}.tmp" && mv "$dir/#{jid}.tmp" "$dir/#{jid}" )
        ( umask 077; echo '#{encoded}' | { base64 -d 2>/dev/null || base64 -D; } > "$dir/#{jid}.config.json" )
        detach=""
        command -v setsid >/dev/null 2>&1 && detach=setsid
        nohup $detach #{Shell.quote_arg(executable)} __async_run #{Shell.quote_arg(module_name)} "$dir/#{jid}.config.json" "$dir/#{jid}" #{limit} </dev/null >/dev/null 2>&1 &
        printf '#{ASYNC_CHILD_PID_MARKER}%s\\n' "$!"
      SCRIPT
    end

    # Marker the remote async launch script prefixes its copy of the
    # target's async dir with, so it can be picked out of the script's own
    # stdout without mistaking an ssh login banner or any other output for it.
    ASYNC_DIR_MARKER = "KRIKRI_ASYNC_DIR="

    # Same trick for the pid of the detached worker, which is what a remote
    # async timeout reports: ansible's async_wrapper puts the pid of the
    # module it killed in its "Timeout exceeded" record (child_pid).
    ASYNC_CHILD_PID_MARKER = "KRIKRI_ASYNC_CHILD_PID="

    # ansible-playbook's default callback announces every polled job's fate
    # once the poll loop ends: "ASYNC OK on <host>: jid=<jid>" for a success
    # and "ASYNC FAILED on <host>: jid=<jid>" for a failure, printed before
    # the task's own error block (callback/default.py's
    # v2_runner_on_async_ok/-_failed). Omitting either made a finished job
    # look silently unfinished next to real ansible output; omitting only
    # the FAILED half (the OK half already existed) left a failed async
    # task's output short one line.
    #
    # A no_log task prints `jid=None` (live-verified vs 2.21.6, both halves):
    # the callback reads the jid out of the callback-shaped result, and
    # ansible's as_result_dict() keeps only its PRESERVE set for a censored
    # result - which carries no ansible_job_id - so result.get leaves None.
    # The ASYNC POLL lines keep the real jid, because they ride the synthetic
    # async_status task, whose own no_log is False.
    private def print_async_outcome(host_name : String, jid : String, failed : Bool, no_log : Bool) : Nil
      outcome = failed ? "ASYNC FAILED" : "ASYNC OK"
      puts "#{outcome} on #{host_name}: jid=#{no_log ? "None" : jid}"
    end

    # The async_status module marks a job failed off the module result's own
    # failed: (or a non-zero rc), which is exactly what Ansible's callback
    # branches on to pick ASYNC FAILED over ASYNC OK.
    private def async_job_failed?(status : JSON::Any) : Bool
      # Real's task-result verdict (live-verified vs 2.21.6): an
      # explicit `failed:` by Python truthiness, else a native
      # `rc != 0` - rc "0" fails, 0.0/False pass, a null failed is no
      # verdict at all. The poll callback branches on the same verdict.
      AsyncJobs.job_failed?(status)
    end

    # Ansible's poll>0 final registered shape (live-verified via
    # `{{ r.keys() | list | to_json }}` on a registered poll: 5 command
    # job): the async_status ACTION plugin's base dict - started,
    # finished, stdout, stderr, stdout_lines, stderr_lines,
    # ansible_job_id, results_file (the Ansible module
    # initializes it, then coerces started/finished to booleans) - merged
    # with the job file's module result the way its merge_hash does:
    # duplicate keys keep their base position with the file's value, the
    # module's own keys append in file order (for a command job: changed,
    # rc, cmd, start, end, delta, msg, failed).
    #
    # *module_stderr* is the module process's own stderr where the job file
    # cannot carry it: the remote worker keeps it in a sidecar file (a shell
    # script cannot edit the job's JSON), and async_wrapper's own rule is
    # the one applied here - only a non-empty stream becomes the result's
    # `stderr`/`stderr_lines`, an empty one leaves the wrapper's "" and []
    # in place (issue #2122).
    private def async_status_wrapped_result(jid : String, status : JSON::Any, results_file : String? = nil, module_stderr : String? = nil) : JSON::Any
      # The same merge the async_status plugin performs (the module's
      # started/finished rules, the action's bool() coercion, the jid
      # overwrite only for a file with no `started`) - the poll loop
      # IS an async_status poll, so the shapes must never drift. Our
      # own job files always carry a bool finished already (the
      # __async_run writer appends it), so the coercion is identity
      # here; a started-only-or-unstarted file follows the module rule.
      merged = JSON.parse({
        "started"        => AsyncJobs.module_started?(status),
        "finished"       => AsyncJobs.module_finished?(status),
        "stdout"         => "",
        "stderr"         => "",
        "stdout_lines"   => [] of String,
        "stderr_lines"   => [] of String,
        "ansible_job_id" => jid,
        "results_file"   => results_file || AsyncJobs.status_path(jid),
      }.to_json).as_h
      if (hash = status.as_h?) && !hash.has_key?("started")
        merged["ansible_job_id"] = JSON::Any.new(jid)
      end
      status.as_h.each do |key, value|
        next if %w[started finished].includes?(key)
        merged[key] = value
      end
      # Ansible's UnifiedTaskResult always exports `changed` (bool, default
      # false) to callbacks and registers, so a job file that omits it -
      # async_wrapper's Timeout exceeded record is one - still carries
      # changed: false in the wrapped poll result.
      merged["changed"] = JSON::Any.new(false) unless merged.has_key?("changed")
      if captured = module_stderr
        AsyncJobs.merge_module_stderr(merged, captured,
          preserve_lines: status.as_h.has_key?("stderr_lines"))
      end
      JSON::Any.new(merged)
    end

    # The job's status file can still be the synchronous launch stub or
    # half-written; any non-JSON text simply means "not finished yet".
    private def parse_async_status(output : String) : JSON::Any?
      JSON.parse(output)
    rescue JSON::ParseException
      nil
    end

    # The module's stderr sidecar is base64'd; a missing or corrupt sidecar
    # (no stderr captured) reads as empty.
    private def decode_async_stderr(raw : String) : String
      Base64.decode_string(raw)
    rescue Base64::Error
      ""
    end

    # The remote-connection half of async: - see execute_async's own
    # comment. Detached launch (poll: 0 returns immediately, real
    # fire-and-forget semantics: the `shutdown -r now` idiom kills the
    # SSH session the moment it starts, which is the point) plus an
    # optional poll loop reading the job's status file back over SSH.
    private def execute_remote_async(task : Task, exec_host : Host, config_json : String, vars : Hash(String, JSON::Any), substitutor : VarSubstitutor?, substituted_become_user : String?) : JSON::Any
      # Same become resolution + validation the non-async remote path
      # applies at its own call site.
      become = false
      become_user = nil
      become_resolved = begin
        substitutor && resolve_task_become(task, exec_host, vars, substitutor)
      rescue ex : UndefinedVariableError
        return keyword_failure_json(ex, task)
      end
      if become_resolved
        become = true
        candidate = substituted_become_user
        become_user = (candidate.nil? || candidate.empty?) ? "root" : candidate
        unless PluginManager.valid_become_user?(become_user)
          return JSON.parse({
            "changed" => false,
            "failed"  => true,
            "msg"     => "become_user #{become_user.inspect} is not a valid username",
          }.to_json)
        end
      end

      config_json = AsyncJobs.mark_sidecar_config(config_json)
      no_log = resolve_task_no_log(task, vars)
      # Same transport-failure conversion execute_remote_plugin applies:
      # a host that dropped off the network before its async: task gets
      # an UNREACHABLE result, not a process-killing upload exception.
      begin
        PluginManager.ensure_uploaded(exec_host, task.module_name, vars)
      rescue ex : PluginUnavailableError
        # Same failed-task shape execute_remote_plugin returns for this
        # (see its typed rescue) - one clean failed task with the
        # actionable message, never a crash or a bogus UNREACHABLE.
        return JSON.parse({"changed" => false, "failed" => true, "msg" => ex.message.to_s}.to_json)
      rescue ex : PluginStagingRefusalError
        return PluginManager.staging_refusal_unreachable_result(ex, vars, exec_host)
      rescue ex : SSHManager::RemoteStagingFailureError
        return PluginManager.remote_staging_unreachable_result(ex, vars, exec_host)
      rescue ex : SSHManager::TransferFailureError
        return PluginManager.transfer_failure_result(ex, vars, exec_host)
      rescue ex : SSHControllerError
        return JSON.parse({"changed" => false, "failed" => true, "msg" => ex.task_failure_msg, "_ansible_no_module_executed" => true}.to_json)
      rescue ex : SshCommandNotExecutableError
        # Same controller-error shape execute_remote_plugin returns: an
        # un-spawnable ssh command line FAILS the task (exit 2), it is
        # not an unreachable (issue #1683).
        return JSON.parse({"changed" => false, "failed" => true, "msg" => ex.task_failure_msg}.to_json)
      rescue ex
        raise ex unless SSHManager.connection_level_exception?(ex)
        detail = ex.message.to_s.strip
        return JSON.parse({
          "changed"     => false,
          "msg"         => SSHUnreachableMsg.unreachable_msg(detail, vars, exec_host),
          "stderr"      => detail,
          "unreachable" => true,
        }.to_json)
      end
      become_pw = Passwords.become(vars, exec_host)
      conn = ConnectionSettings.resolve(exec_host, vars)
      substituted_become_flags = resolve_task_become_flags(task, exec_host, vars, substitutor)
      substituted_become_method = resolve_task_become_method(task, exec_host, vars, substitutor)
      # Real ansible runs the async wrapper itself through the connection's
      # become escalation, so ~/.ansible_async is resolved in the become
      # user's home and the job file is owned by that user - both the launch
      # and a later async_status task (which also runs as the become user)
      # must agree on that directory. The plugin path itself is plain here
      # because the whole launch script below runs as the become user.
      target = PluginManager.remote_plugin_target(task.module_name, false, nil, conn.become_baseline_user, nil, nil, PluginManager.remote_term_forwarding(vars, conn), conn.staging_user, nil)
      connection_host = conn.conn_host
      user = conn.user
      identity_file = conn.identity_file
      extra_args = conn.ssh_extra_options

      jid = AsyncJobs.generate_jid
      # The shell plugin's `async_dir` option: the task's ansible_async_dir
      # var outranks the process's ANSIBLE_ASYNC_DIR/ini tiers, exactly as
      # ansible's shell plugin resolves it. Hardcoding ~/.ansible_async here
      # split the launch from async_status (which does honor the var) when a
      # play pins ansible_async_dir to the login user's home under become
      # (krikri#3784): the job landed in /root while the poll looked in
      # /home/admin. A leading ~ stays literal so the target shell expands it
      # in the become user's home, like ansible's async_wrapper does.
      configured_dir = vars["ansible_async_dir"]?.try(&.as_s?).try { |v| v.empty? ? nil : v } || AsyncJobs.configured_dir
      dir = if configured_dir
              configured_dir.starts_with?("~") ? configured_dir : Shell.quote_arg(configured_dir)
            else
              "~/.ansible_async"
            end
      encoded = Base64.strict_encode(config_json)
      # base64 alphabet can't break shell quoting; the tmp+mv makes the
      # status file's appearance atomic for the poll loop below (a
      # partial stdout write would otherwise parse as garbage mid-read).
      #
      # The initial status stub is written SYNCHRONOUSLY in the launch
      # script, before the worker detaches - Ansible's own
      # async_wrapper does the same (the job file exists with
      # started: true/finished: false the moment the module returns, so an
      # async_status: poll can never race it). Without the stub, the
      # poll's first read raced the SSH channel teardown: the nohup'd
      # worker could be killed by the session closing before it ever
      # exec'd, leaving NO status file at all and every poll answering
      # "could not find job" (found live via modules_systems.yml's async
      # probe - flaky, older runs won the race). The stub also means a
      # worker killed mid-flight shows as started-but-not-finished
      # instead of not-found, which is what Ansible reports too.
      #
      # The worker is detached with setsid when the target has it
      # (util-linux and busybox both do), and its stdin is /dev/null:
      # over SSM the launch runs inside the session's pty, so a worker
      # that kept the pty as stdin would hold the shell op open, and a
      # worker left in the session's process group could be reaped
      # whenever the agent closes the channel. A live run on a real
      # target (issue #1693) showed even a bare `&` child outliving
      # TerminateSession, so setsid is the belt-and-braces form rather
      # than a requirement - but it is also what Ansible's own
      # async_wrapper does (os.setsid in the worker).
      #
      # The args file and the become-password wrapper are created under
      # `umask 077`: the args file carries the full module params
      # (potentially secrets) and, with a become password, `.run` carries
      # that password in plaintext. The whole launch script runs as the
      # become user (see run_script below), so the job files land in that
      # user's home and are owned by it, matching ansible's async_wrapper.
      # The worker is started outside that
      # subshell, so the module itself keeps the target's normal umask
      # (Ansible's async_wrapper runs its worker under 022).
      # The module runs as a supervisee of the worker below, which also owns
      # an async: timer: ansible's async_wrapper SIGKILLs the module's whole
      # process group when the budget expires and records it in the job
      # file, and both halves matter. Without the kill a poll:0 job simply
      # ran to completion - this role's `async: 1, poll: 0`,
      # `shell: sleep 2 && shutdown -r now` really rebooted the host under
      # this engine while real ansible had already killed the shell (issue
      # #1899) - and without the record a later async_status: saw a job that
      # never finished. `timeout -s KILL` runs the module in a process group
      # of its own and signals that whole group, which is what takes a shell
      # module's `sh -c` (and everything under it) down with the module
      # instead of leaving it orphaned and running. A target without
      # `timeout` falls back to the untimed run this engine always did.
      limit = task.async_seconds || raise "BUG: async_seconds missing"
      module_command = "#{target} < #{dir}/#{jid}.config.json"
      module_encoded = Base64.strict_encode(module_command)
      # The module's stderr goes to its OWN file, the way async_wrapper
      # gives the module a separate stderr pipe: a module that writes there
      # (the dnf module's interpreter-probe tracebacks, issue #2122) would
      # otherwise land its text in the result stream and make the whole job
      # file unparsable. async_wrapper keeps that stream aside and folds it
      # into the job file only when non-empty; here the controller does that
      # fold on the finished read below, since a shell worker cannot edit
      # the JSON it produces.
      worker = <<-WORKER
        ( umask 077; echo '#{module_encoded}' | { base64 -d 2>/dev/null || base64 -D; } > #{dir}/#{jid}.mod )
        if command -v timeout >/dev/null 2>&1; then
          timeout -s KILL #{limit} sh #{dir}/#{jid}.mod > #{dir}/#{jid}.tmp 2> #{dir}/#{jid}.err &
        else
          sh #{dir}/#{jid}.mod > #{dir}/#{jid}.tmp 2> #{dir}/#{jid}.err &
        fi
        mod=$!
        wait $mod
        st=$?
        if [ "$st" -eq 124 ] || [ "$st" -eq 137 ]; then
          printf '{"msg": "Timeout exceeded", "failed": true, "child_pid": %s}' "$mod" > #{dir}/#{jid}.timeout.tmp
          mv #{dir}/#{jid}.timeout.tmp #{dir}/#{jid}
          rm -f #{dir}/#{jid}.tmp #{dir}/#{jid}.err #{dir}/#{jid}.mod
          exit 0
        fi
        mv #{dir}/#{jid}.tmp #{dir}/#{jid}
        [ -s #{dir}/#{jid}.err ] || rm -f #{dir}/#{jid}.err
        rm -f #{dir}/#{jid}.mod
      WORKER
      worker_encoded = Base64.strict_encode(worker)
      launch = <<-SCRIPT
        mkdir -p #{dir}
        printf '#{ASYNC_DIR_MARKER}%s\\n' #{dir}
        echo '{"started": true, "finished": false, "ansible_job_id": "#{jid}"}' > #{dir}/#{jid}
        ( umask 077; echo '#{encoded}' | { base64 -d 2>/dev/null || base64 -D; } > #{dir}/#{jid}.config.json )
        ( umask 077; echo '#{worker_encoded}' | { base64 -d 2>/dev/null || base64 -D; } > #{dir}/#{jid}.run )
        detach=""
        command -v setsid >/dev/null 2>&1 && detach=setsid
        nohup $detach sh #{dir}/#{jid}.run </dev/null >/dev/null 2>&1 &
        printf '#{ASYNC_CHILD_PID_MARKER}%s\\n' "$!"
      SCRIPT

      run_script = ->(script : String) do
        wrapper = PluginManager.become_shell_wrapper(script, become, become_user, conn.become_baseline_user, become_pw, substituted_become_flags, substituted_become_method)
        SSHManager.exec_script(connection_host, user, wrapper[:command], conn.port, identity_file: identity_file, extra_args: extra_args, ssh_executable: conn.ssh_executable, connection: conn)
      end

      launched = run_script.call(launch)
      if launched[:exit_code] != 0
        return JSON.parse({
          "changed" => false,
          "failed"  => true,
          "msg"     => "remote async launch failed: #{launched[:stderr].strip}",
        }.to_json)
      end

      # The launch script reports where the shell's own ~ expansion put the
      # async dir, so a finished job's registered results_file carries the
      # target's absolute path like Ansible's does (its async_status action
      # plugin resolves ~/.ansible_async on the remote host). Without it the
      # wrapped result had no path to report at all (issue #1397).
      remote_async_dir = launched[:stdout].lines.find(&.starts_with?(ASYNC_DIR_MARKER)).try(&.lchop(ASYNC_DIR_MARKER).strip)
      results_file = remote_async_dir ? File.join(remote_async_dir, jid) : AsyncJobs.status_path(jid)
      # The detached worker's own pid, reported the same way. The worker's
      # own timer is what normally records a timeout, with the module's pid
      # in child_pid (the slot async_wrapper fills with the pid it killed);
      # this value only backs the controller-side synthesis below, for a job
      # whose worker died before it could write anything. It is the `&`
      # job's pid: nohup/setsid exec in place here (the launch runs in a
      # non-interactive shell, so the child is not a process-group leader
      # and setsid does not fork); under a job-control shell setsid would
      # fork and child_pid would name the exiting parent instead.
      remote_child_pid = launched[:stdout].lines.find(&.starts_with?(ASYNC_CHILD_PID_MARKER)).try(&.lchop(ASYNC_CHILD_PID_MARKER).strip).try(&.to_i64?)

      poll = task.poll_seconds || AnsibleConfig.poll_interval
      if poll <= 0
        return JSON.parse({
          "changed"        => true,
          "failed"         => false,
          "started"        => true,
          "finished"       => false,
          "ansible_job_id" => jid,
          "results_file"   => results_file,
        }.to_json)
      end

      poll_async_job(exec_host.name, jid, poll, (task.async_seconds || raise "BUG: async_seconds missing"), no_log,
        reader: -> {
          check = run_script.call("cat #{dir}/#{jid} 2>/dev/null")
          output = check[:stdout].strip
          status = parse_async_status(output) if output.size > 0
          # The file can still hold the synchronous launch stub
          # (started: true, finished: false) - when the worker dies with the
          # session or simply outlives a poll tick, that stub is NOT
          # the job's result. Returning it here reported a
          # still-running (or dead) job as an ok: task (found via
          # Aplyca.AnsibleTower's async setup.sh round: Ansible polled
          # the job to its rc=1 failure while krikri answered with the
          # stub). Only a finished status is final; keep polling to
          # the deadline, then the same async-timeout failure
          # ansible-core reports.
          (status && AsyncJobs.finished?(status)) ? status : nil
        },
        on_finished: ->(status : JSON::Any) {
          # The job file holds the module's raw result only - Ansible's
          # async_status ACTION plugin wraps it in its base dict, which
          # is what a registered poll>0 result (and the fatal: dump of a
          # failed one) carries on real ansible.
          #
          # The module's stderr sidecar (see the worker's own comment) is
          # folded in here, once, exactly where async_wrapper folds the
          # stderr it captured around the module run. It travels base64'd
          # rather than straight out of the ssh command so its bytes
          # arrive verbatim: a traceback's newlines and quoting must not
          # go through the shell's own output handling.
          raw = run_script.call("base64 < #{dir}/#{jid}.err 2>/dev/null | tr -d '\\n'")[:stdout].strip
          captured = decode_async_stderr(raw)
          async_status_wrapped_result(jid, status, results_file, module_stderr: captured)
        },
        build_timeout: -> {
          # An ssh round trip pushes the final read past the instant the budget
          # expires, so here it lands AFTER async_wrapper's own timer wrote its
          # timeout record: the last poll sees a FINISHED job whose module result
          # is {"msg": "Timeout exceeded", "failed": true, "child_pid": <pid>},
          # and the async_status wrapper carries that record plus
          # started/finished/stdout/stderr (live-verified vs ansible-core 2.21.6
          # over ssh with `async: 5, poll: 3`).
          # The wrapper's own record has neither changed nor failed: both are
          # plain bool fields on ansible's exported result, so the callback dump
          # and the register still show changed/failed (live-verified).
          timeout_status = {
            "msg"     => JSON::Any.new("Timeout exceeded"),
            "failed"  => JSON::Any.new(true),
            "changed" => JSON::Any.new(false),
          } of String => JSON::Any
          if pid = remote_child_pid
            timeout_status["child_pid"] = JSON::Any.new(pid)
          end
          async_status_wrapped_result(jid, JSON::Any.new(timeout_status), results_file)
        })
    end

    # reboot:/group_by: are controller-side action plugins with no
    # uploaded binary; their implementations live in
    # executor_task_exec.cr (execute_reboot/execute_group_by).
    #
    # ansible.builtin.set_stats is a controller-side ACTION plugin
    # (plugins/action/set_stats.py), not a module: `data` defaults to an
    # empty dict when the argument is absent entirely, every other
    # non-dict value (a string, an explicit null, a list, a number) fails
    # with the action's own wording, and the applied stats ride back in
    # the result's `ansible_stats` key. All shapes live-verified against
    # ansible-core 2.21.6 (issue #1242).
    private def execute_set_stats(params : Hash(String, String), host : Host, vars_context : Hash(String, JSON::Any)) : JSON::Any
      data = if raw = params["data"]?
               set_stats_data(raw)
             else
               JSON.parse("{}")
             end
      unless data && data.as_h?
        msg = "The 'data' option needs to be a dictionary/hash"
        # A controller-side ACTION failure: Ansible's [ERROR] chain has no
        # "Module failed." middle segment, it reads "Task failed: Action
        # failed: <msg>" (see ResultDisplay's _ansible_action_level route).
        return JSON.parse({
          "changed"               => false,
          "failed"                => true,
          "msg"                   => msg,
          "_ansible_action_level" => true,
          "_ansible_error_detail" => "Action failed: #{msg}",
        }.to_json)
      end

      aggregate = set_stats_boolean(params["aggregate"]?, default: true)
      per_host = set_stats_boolean(params["per_host"]?, default: false)

      # set_stats validates every `data` key with validate_variable_name
      # in insertion order, after `aggregate`/`per_host` are read (real's
      # loop order - a bad bool option therefore fails first). A
      # non-string YAML sub-key's type rides the DATA_KEY_TYPES_SUFFIX
      # payload the parser appended to the `data` value (issue #2673):
      # the refusal text is real's, and the marker keys travel on the
      # result for ResultDisplay's cause segment (bool/None keys print
      # `Origin: <unknown>` there, exactly as set_fact's do).
      # Both the `data` JSON keys and the DATA_KEY_TYPES_SUFFIX payload are
      # keyed by the Python iso text for a YAML Time sub-key (issue #3626),
      # so the lookup below still matches; ResultDisplay locates the key's
      # Origin with its date-aware fallback from that same key text.
      key_types = (raw_data = params["data"]?) ? Krikri.data_key_types(raw_data) : nil
      data.as_h.each do |key, value|
        if native = key_types.try(&.[key]?)
          type_name = if native.as_h? && native.as_h.has_key?("$time")
                        Krikri.varname_key_date_type(native.as_h["$time"].as_s) || "date"
                      else
                        Krikri.varname_key_type_name(native, key)
                      end
          display = case raw = native.raw
                    when Bool then raw ? "True" : "False"
                    when Nil  then "None"
                    else           key
                    end
          invalid = Krikri.invalid_variable_name_text(display, type_name, ->(text : String) { ResultDisplay.python_repr_string(text) })
          return JSON.parse({
            "changed"               => false,
            "failed"                => true,
            "msg"                   => "Task failed: #{invalid}",
            "_ansible_action_level" => true,
            "_ansible_error_detail" => invalid,
            "_ansible_varname_key"  => type_name == "NoneType" ? "none" : (type_name == "bool" ? "unknown" : "origin"),
            "_ansible_varname_text" => display,
          }.to_json)
        end
        CustomStats.set(key, value, aggregate, host.name, per_host)
      end

      JSON.parse({
        "changed"       => false,
        "failed"        => false,
        "ansible_stats" => {
          "data"      => data,
          "per_host"  => per_host,
          "aggregate" => aggregate,
        },
      }.to_json)
    end

    # The value behind set_stats' `data`, or nil for every shape Ansible's
    # action plugin rejects. A literal YAML mapping and a whole-span dict
    # template both carry NATIVE_TYPED_PREFIX (parse_module_params /
    # substitute_task_params), which is what separates them from a STRING
    # that merely looks like JSON - Ansible rejects that one.
    private def set_stats_data(raw : String) : JSON::Any?
      return nil unless raw.starts_with?(Krikri::NATIVE_TYPED_PREFIX)
      # The DATA_KEY_TYPES_SUFFIX payload (issue #2673) is not part of
      # the JSON document - split it off before parsing, exactly like
      # every other consumer of this marked value.
      body = raw[Krikri::NATIVE_TYPED_PREFIX.size..]
      if at = body.index(Krikri::DATA_KEY_TYPES_SUFFIX)
        body = body[0...at]
      end
      Krikri.decode_native_wire_json(body)
    rescue JSON::ParseException
      nil
    end

    # ansible's non-strict boolean() over a set_stats option. `default` is
    # the action plugin's own initial value, used only when the argument
    # is absent or an explicit null (`if val is not None`); every
    # unrecognized value is False, exactly like boolean(..., strict=False).
    private def set_stats_boolean(raw : String?, default : Bool) : Bool
      return default if raw.nil? || raw == Krikri::NONE_SENTINEL
      native = if raw.starts_with?(Krikri::NATIVE_TYPED_PREFIX)
                 begin
                   Krikri.decode_native_wire_json(raw[Krikri::NATIVE_TYPED_PREFIX.size..])
                 rescue JSON::ParseException
                   # A malformed typed payload reads as not-a-boolean (false below).
                   nil
                 end
               else
                 Krikri.non_string_scalar(raw) || JSON::Any.new(raw)
               end
      return false unless native
      case value = native.raw
      when Bool
        value
      when Int32, Int64, Float64
        value == 1
      when String
        case value.strip.downcase
        when "y", "yes", "on", "1", "true", "t"  then true
        when "n", "no", "off", "0", "false", "f" then false
        else                                          false
        end
      else
        false
      end
    end

    # *display*, when given, prints a re-run result the same way the
    # caller printed the original one: ansible's debugger runs after the
    # result has gone through the callback, so a redo has to display its
    # own result rather than replace one the caller already printed.
    private def debug_if_requested(task : Task, host : Host, result : JSON::Any,
                                   display : Proc(JSON::Any, Nil)? = nil) : JSON::Any
      setting = task.debugger || @debugger
      # ansible's `debug` strategy (also reachable as
      # ANSIBLE_STRATEGY=debug) is linear with the debugger globally
      # enabled: every failing or unreachable task prompts, with the
      # task's own ignore_errors: suppressing it
      # (TASK_DEBUGGER_IGNORE_ERRORS defaults true) - live-verified
      # against ansible-core 2.21.6. A `debugger:` keyword written on the
      # play or task still wins over the strategy.
      global = setting.nil? && debug_strategy? && !task.ignore_errors_kw.value?
      triggered = ->(res : JSON::Any) {
        global ? TaskDebugger.globally_triggered?(res) : TaskDebugger.triggered?(setting, res)
      }
      return result unless triggered.call(result)

      current = result
      # `task_vars[...] = v` typed at the prompt lands here once
      # `u`/`update_task` promotes it, and is merged into the context
      # every subsequent redo builds - Ansible's own semantics,
      # where a task_vars edit changes nothing until `u` re-templates
      # the task (verified against ansible-core 2.19.4: assign + `r`
      # alone re-runs the ORIGINAL command).
      var_overrides = Hash(String, JSON::Any).new
      loop do
        debug_vars = build_vars_context(task, host)
        var_overrides.each { |key, value| debug_vars[key] = value }

        case TaskDebugger.run(render_task_name_for_display(task, host), host.name, current,
          debug_vars, task, var_overrides)
        in TaskDebugger::Outcome::Continue
          return current
        in TaskDebugger::Outcome::Redo
          # `r` re-runs the task and re-evaluates the trigger against the
          # new result, so a still-failing task prompts again - which is
          # the point of being able to fix something and retry.
          rerun_vars = build_vars_context(task, host)
          var_overrides.each { |key, value| rerun_vars[key] = value }
          rerun = execute_task_once(task, host, rerun_vars)
          current = rerun if rerun
          display.try &.call(current)
          return current unless triggered.call(current)
        end
      end
    end

    # *warn* is false for the label a RUNNING include-family iteration
    # shows: real collects the failure as a warning on that iteration's
    # result and IncludedFile's own processing drops the result (with its
    # warnings) instead of handing it to the callback, so only a skipped
    # include iteration ever prints it (see warn_include_item_label_failure).
    private def item_label_for(task : Task, item : JSON::Any, vars_context : Hash(String, JSON::Any), host : Host, warn : Bool = true) : String
      if label = task.loop_kw.label
        # Strict, like real's templar, so a missing attribute on the item
        # ("object of type 'dict' has no attribute 'name'") or an
        # undefined reference is DETECTED before falling back: ansible-core
        # 2.21 catches the failure in _populate_item_label, only WARNS and
        # keeps the raw loop value as that item's label, so the task still
        # runs and fails (or not) on its own merits (issue #2413; 2.19
        # failed the item instead).
        # output: true - a label yielding a dict/list is stringified as
        # Python repr (`{'a': True}`), as Jinja does, not compact JSON.
        begin
          rendered = VarSubstitutor.new(vars: vars_context, host_name: host.name).substitute(label, strict: true, output: true)
          return rendered if rendered
        rescue ex : UndefinedVariableError | VariableSubstitutor::TemplateSyntaxError | ExpressionFailure | VariableSubstitutor::FilterEngine::FilterFailureError
          if warn
            detail = ex.message || label
            cause = if ex.is_a?(Krikri::FilterPluginError) ||
                       ex.is_a?(Krikri::FilterPluginTemplateError) ||
                       ex.is_a?(Krikri::TestPluginError)
                      ex.cause_text
                    end
            ResultDisplay.emit_loop_label_failure_warning(task.source_file, task.source_line, label, detail, cause)
          end
        end
      end
      item_display(item)
    end

    # The skipped iteration of an include-family loop DOES show the label
    # warning: its skip result reaches the callback, which prints the
    # result's warnings with the item's line, while a RUNNING include's
    # result never does (live-verified vs 2.21.6: a when:-false looped
    # include_tasks warns, its running sibling prints no block at all).
    private def warn_include_item_label_failure(task : Task, vars_context : Hash(String, JSON::Any), host : Host) : Nil
      return unless task.loop_kw.label
      return unless item = vars_context[loop_var_name_for(task, host.name)]?
      item_label_for(task, item, vars_context, host)
    end

    # Display-only label for the include-style per-iteration lines
    # (`included:` and the handler include's skip suffix) and for the
    # looped-handler item lines (the per-item ok/skipping suffixes).
    # *warn* is false for the RUNNING include's own `included:` line (see
    # item_label_for); a looped handler's item lines keep warning, as real's
    # handler results do reach the callback.
    private def include_item_display_label(task : Task, item : JSON::Any, vars_context : Hash(String, JSON::Any), host : Host, warn : Bool = true) : String
      # Ansible censors the loop item on the include-style per-iteration
      # lines (`included:`/`skipping:`) when the include's own no_log
      # resolves true - the item can itself be the secret (issue #613).
      return "(censored due to no_log)" if resolve_task_no_log(task, vars_context)
      item_label_for(task, item, vars_context, host, warn: warn)
    end

    private def included_line_item_label(task : Task, item_label : String?, label_value : JSON::Any? = nil, vars_context : Hash(String, JSON::Any)? = nil) : String?
      if item_label
        # A LOOPED include's label censors on the raw no_log keyword (any
        # templated value, even one resolving false, and equally a quoted
        # "false") - the per-iteration task copy ansible builds for each
        # loop item never gets no_log post-validated, so
        # IncludedFile.process_include_results sees the raw truthy value
        # (issue #613, live-verified vs 2.19; issue #1088 added the
        # quoted-string spelling).
        return "(censored due to no_log)" if task.no_log_raw_truthy?
        # Ansible's v2_playbook_on_include then adds ` => (item=...)` only
        # `if label:` - the PYTHON truthiness of the label OBJECT, so a
        # falsy loop item ({}, [], "", 0, false, None) prints the included:
        # line bare (live-verified vs 2.19.11 on T2L.php's `included:
        # tasks/configure_php.yml for testhost` with item {}). The
        # `skipping:`/`ok:` per-item lines have no such gate.
        gated = task.loop_kw.label ? JSON::Any.new(item_label) : label_value
        return nil if gated && Krikri.python_falsy?(gated)
        return item_label
      end
      # A NON-looped no_log include has no loop item, yet its included:
      # line still prints ` => (item=(censored due to no_log))`: ansible
      # stuffs _ansible_no_log into the IncludedFile's special vars for ANY
      # no_log include (loop or not), and the callback's _get_item_label
      # returns the censored string from it - truthy on its own, so the
      # suffix prints even though no loop item exists (issue #805,
      # Temelio.secrets' no_log include_tasks: statements). The non-looped
      # rule is the RESOLVED no_log, unlike the looped one above: without a
      # per-iteration copy, ansible post-validates no_log on the original
      # task, so a templated value resolving false shows the line bare
      # (live-verified vs 2.19.11).
      return "(censored due to no_log)" if resolve_task_no_log(task, vars_context)
      nil
    end

    # The looped include's label object for the included: line's
    # truthiness gate: the loop_control.label's rendered text when one is
    # set (that is what Ansible stores as _ansible_item_label), else the
    # bound item itself under loop_var or "item".
    private def included_line_label_value(task : Task, item_label : String?, vars_context : Hash(String, JSON::Any)) : JSON::Any?
      return JSON::Any.new(item_label) if task.loop_kw.label
      bound = vars_context[vars_context["ansible_loop_var"]?.try(&.as_s?) || task.loop_kw.var || "item"]?
      bound
    end

    private def item_display(item : JSON::Any) : String
      # Ansible's loop-item label is Python's repr of the item, not
      # JSON: booleans render True/False, dicts/lists use single-quoted
      # `{'k': 'v'}`/`['a']`, None for null. A bare string is shown without
      # quotes. `.to_json` gave lowercase true/false and double quotes, so
      # `(item=...)` diverged from real for any non-string item.
      item.raw.is_a?(String) ? item.as_s : ResultDisplay.python_repr(item)
    end

    # Whether *host*'s `meta: end_role` already ended the role *task*
    # belongs to. Identity: the role invocation - a dynamic include_role
    # run stamps its freshly-loaded tasks with a per-invocation token
    # (Task#role_invocation_id), so two invocations of the same role are
    # independent; a statically loaded role (roles:/import_role:) keys on
    # its filesystem root (task.role_path), which is unique per play
    # there. Tasks outside any role are never affected.
    private def role_ended_for_host?(task : Task, host : Host) : Bool
      key = task.role_invocation_id || task.role_path
      return false unless key
      ended = @role_ended_hosts[key]?
      ended ? ended.includes?(host.name) : false
    end

    # Whether *host*'s per-host dependency-dedup tally already credits a
    # non-skipped completion of the identity *task* carries (role_dedup_
    # key from its meta/main.yml dependency load, issue #320) to a
    # DIFFERENT occurrence. Real's read-back before every role-task run:
    # the owner occurrence keeps running all its own tasks, and a later
    # identical occurrence is silently skipped - no banner, no
    # `skipping:` line, no recap entry (real's strategy drops the whole
    # already-run role batch from the queue). An untallied key (nothing
    # ran yet, e.g. every earlier task skipped) returns false so the
    # occurrence runs, exactly like real only skipping when the role
    # actually ran before.
    private def role_dep_dedup_skipped_for_host?(task : Task, host : Host) : Bool
      key = task.role_dedup_key
      occurrence = task.role_occurrence_id
      return false unless key && occurrence
      # Only a gated occurrence (its own allow_duplicates: false, or a
      # dependency load under a meta that forbids duplicates) skips;
      # untagged-by-gate occurrences still credit the tally when they run.
      return false unless task.role_dedup_gated?

      owner = @ran_dep_role_occurrences_mutex.synchronize do
        @ran_dep_role_occurrences[host.name]?.try(&.[key]?)
      end
      !!owner && owner != occurrence
    end

    # Credits a completed non-skipped task result to *task*'s dependency
    # identity in *host*'s tally. Callers pass only through the paths that
    # actually booked a result (finish_single_task, finish_looped_task,
    # swallow_when_error, the include statement's own ok credits), so this
    # mirrors real's role._had_task_run being set from the RESULT callback
    # - a result that is ok/changed/failed/rescued/ignored marks the run,
    # while a `when:`-false skip (or a loop whose every item skipped)
    # never does. First writer wins: the earliest occurrence to complete
    # a non-skipped task for this host becomes the tally's owner, and no
    # later occurrence can displace it.
    private def mark_role_dep_ran(task : Task, host : Host) : Nil
      return unless (key = task.role_dedup_key) && (occurrence = task.role_occurrence_id)

      @ran_dep_role_occurrences_mutex.synchronize do
        (@ran_dep_role_occurrences[host.name] ||= Hash(String, Int64).new)[key] ||= occurrence
      end
    end

    # Dispatches a `meta:` task's action (see validate_meta_action for
    # the recognized set). Until:/retries:/delay: retry handling lives
    # in executor_loops.cr, not here.
    private def execute_meta(task : Task, host : Host, handler_context : Bool = false) : Nil
      # Ansible reads the meta action from the task args' _raw_params
      # at strategy time and raises for anything it doesn't recognize -
      # INCLUDING the literal None Ansible reports when _raw_params is unset
      # (a null value, an empty string, or the generator's
      # `meta: {free_form: noop}` mapping shape). The raise happens after
      # the PLAY/TASK banners and is a run-level AnsibleError, not a task
      # result: the [ERROR] block goes to stderr with the task's Origin,
      # nothing further runs, and there is no recap - rc 1 (live-verified
      # vs 2.19.11). See PlaybookParser.parse_meta_task for the parse-time
      # shapes this engine still refuses outright.
      action = validate_meta_action(task)
      # Real's linear strategy calls _execute_meta once per host, and that
      # call is what sends the task-start callback - so the actions it does
      # NOT mark run_once print one TASK banner per host. The run loop
      # printed this task's first one; this emits the repeats (a handler's
      # own RUNNING HANDLER banner belongs to HandlerRunner, hence the
      # handler_context exemption).
      emit_meta_repeat_banner(task, host) unless handler_context
      # A `meta: flush_handlers` reached from inside a handler run is a
      # run-level AnsibleError in real (its flush branch raises when the
      # host's iterator state is HANDLERS): the bare [ERROR] line on
      # STDERR, rc 1, no recap. It must not recurse into the flush.
      abort_meta_handler_flush if handler_context && action == "flush_handlers"
      # Three actions refuse a `when:` outright: real's strategy warns
      # once ("<action> task does not support when conditional") and then
      # never evaluates the conditional, so the action still takes effect
      # (a `when: false` refresh_inventory DOES re-read the inventory, and
      # a raising conditional is no failure at all). Any when: the task
      # effectively carries triggers the warning - its own, or one a
      # block:/role/static import contributes (real's Task.when inherits
      # that parent chain), but NOT one an include_tasks:/include_role:
      # statement carries, whose loaded parent real treats as dynamic and
      # leaves out of its children's Task.when (live-verified vs 2.21.6
      # across all of those shapes). See warn_meta_when_unsupported for
      # the one shape that does not arrive merged into when_condition.
      warn_meta_when_unsupported(task)
      # Real's META: vv line prints from _execute_meta itself, i.e. BEFORE
      # the flush's handlers run and before a play/host ends. end_role is
      # the exception: its branch rebinds `task` to the IMPLICIT
      # role_complete task it stops at, and real renders an implicit
      # task's META line through display.debug (ANSIBLE_DEBUG only) - so
      # an executed end_role prints nothing at -vv (its SKIP line still
      # prints, from the not-skipped branch's own task).
      emit_meta_annotation(meta_action_message(task, host)) unless action == "end_role"
      case action
      when "flush_handlers"
        # Called once per host by the outer per-task host loop in #run,
        # but @tasks.each is sequential across tasks - every active host
        # has already finished every task BEFORE this one by the time any
        # of them reaches it, so running the full (cross-host)
        # HandlerRunner#run here is correct regardless of which host
        # triggers it first. Subsequent per-host calls for this same
        # meta task are harmless no-ops: HandlerRunner#run clears each
        # host's notified set after running, so any_notified? is false
        # for the 2nd..Nth host and #run returns immediately without
        # re-printing anything.
        #
        # A LINEAR strategy dispatch is the exception: real prints every
        # host's flush banner/META: line before it runs any handler, so the
        # batch loop defers the actual run until its host loop is done (see
        # run_task_batch's own @meta_flush_deferred comment) - issue #2633.
        if @meta_flush_deferred
          @meta_flush_pending = true
        else
          run_handlers
        end
      when "end_host"
        # Per-host - verified against ansible-playbook: a 2nd host
        # whose own `when:` makes it skip this exact task entirely keeps
        # running normally afterward, unlike end_play below. Reuses
        # halted_hosts (already excludes this host from every remaining
        # task in this play, including nested block:/rescue:/always:,
        # and - also verified live - suppresses its own pending notified
        # handlers at the end-of-play flush, exactly like a real
        # failure) but tracked separately in ended_hosts so it's NOT
        # treated as a failure for the exit code or carried forward into
        # later plays.
        @halted_hosts.add(host.name)
        @ended_hosts.add(host.name)
      when "end_play"
        # Global, NOT per-host - verified against ansible-playbook:
        # even a host whose own `when:` skips this exact task entirely
        # (never itself executes this branch) still gets halted for the
        # rest of the play the moment ANY other host does. So this halts
        # every currently-active host in the whole play, not just
        # `host` - @hosts is the play's own full host list, available on
        # the executor regardless of which single host's fiber is
        # running this code.
        @hosts.each do |other|
          next if @halted_hosts.includes?(other.name)
          @halted_hosts.add(other.name)
          @ended_hosts.add(other.name)
        end
      when "clear_host_errors"
        # Global, NOT scoped to `host` - same shape as end_play above,
        # and for the same reason: Ansible's own doc wording
        # ("clears the failed state from hosts specified in the PLAY'S
        # LIST OF HOSTS") and live verification both show it acts on
        # every failed host in the play, not just whichever host(s)
        # happen to still be active enough to individually execute this
        # meta task - a host that already failed earlier in this play is
        # EXCLUDED from this task too (same halted_hosts gate as any
        # other), so if clearing were scoped to `host` alone, the failed
        # host itself could never reach this code to clear its own
        # error, making the feature unusable exactly the way the
        # community.general docs' own example uses it (a failing task
        # immediately followed by clear_host_errors in the same task
        # list). Also confirmed live: clears the failure for SUBSEQUENT
        # plays (the failed host is back for play 2) but leaves
        # halted_hosts itself untouched, so the current play still does
        # not resume for that host - matching "does NOT continue
        # execution in the current play" exactly.
        @hosts.each do |other|
          @cleared_error_hosts.add(other.name) if @halted_hosts.includes?(other.name)
        end
      when "end_batch"
        # Ansible's end_batch ends the current `serial:` batch (all
        # its hosts, like end_play but without the end_play flag). This
        # engine doesn't model serial batching - one batch per play - so
        # end_batch IS end_play here (verified against ansible-core
        # 2.19.4's own strategy code: both call iterator.end_host for
        # every host in the play; only end_play additionally raises
        # AnsibleEndPlay, which the playbook executor handles by ending
        # THIS play only - so the observable behavior matches).
        @hosts.each do |other|
          next if @halted_hosts.includes?(other.name)
          @halted_hosts.add(other.name)
          @ended_hosts.add(other.name)
        end
      when "end_role"
        # Per-host role-scoped early return (ansible-core 2.18+).
        # Ansible consumes the role's remaining tasks for this host
        # silently in the iterator - no banners, no recap counters - and
        # stops at the role's implicit `role_complete` boundary, so
        # parent roles and role dependencies are unaffected. Keyed on
        # the role INVOCATION (Task#role_invocation_id for a dynamic
        # include_role, the role path for a static one): verified against
        # ansible-core 2.19.4 that a looped include_role whose first
        # item ends the role still runs the second item in full.
        if key = task.role_invocation_id || task.role_path
          ended = (@role_ended_hosts[key] ||= Set(String).new)
          ended.add(host.name)
        else
          # Ansible rejects end_role outside a role at PARSE time
          # ("Cannot execute 'end_role' from outside of a role") - a
          # play-level one is caught before any play runs
          # (krikri-playbook.cr's own flattened-list check); this branch
          # only covers one reached through a dynamic include_tasks:
          # body, where the file is loaded too late for that check.
          # Fails the task for this host instead of aborting the run -
          # the same "which tasks ran" divergence the role-private
          # custom-module scope cut already documents.
          connection_host = host.name
          puts "failed: [#{connection_host}]".colorize(:red)
          puts "  Cannot execute 'end_role' from outside of a role".colorize(:red)
          @results[host.name]["failed"] += 1
          @halted_hosts.add(host.name)
        end
      when "reset_connection"
        # Drop the host's persistent connection state (resident plugin
        # daemons + ssh ControlMaster sockets); the next task reopens
        # fresh connections. Ansible's result carries msg
        # "reset connection" (or "no connection, nothing to reset") and
        # counts in no recap bucket - a META: vv line only - so nothing
        # is printed or counted here either.
        SSHManager.reset_connection(host.name)
      when "noop"
        # Ansible's own doc: "this literally does 'nothing'."
      when "role_complete"
        # Real's role_complete branch acts only on the IMPLICIT task the
        # iterator inserts at a role's end (task.implicit); written
        # explicitly it is a valid action that does nothing at all - it
        # still prints its META: vv line and takes no recap bucket, and
        # its `when:` is never evaluated (see meta_ignores_when?).
      when "refresh_inventory"
        # Ansible's own doc, verified live: refreshing does NOT add
        # hosts to (or remove them from) the CURRENT play's own host
        # loop - only a LATER play's own `hosts:` pattern match sees the
        # new data, since that's computed fresh from the shared
        # Inventory object each time (krikri-playbook.cr's own per-play
        # `matched_hosts = inventory.get_hosts(...)`). Re-parsing and
        # reload_from!-ing in place (rather than just swapping in a new
        # Inventory reference) is what makes that "shared object" premise
        # true without any callback plumbing back up to krikri-playbook.cr -
        # see Inventory#reload_from!'s own comment. A no-op (not an
        # error) when no inventory_path was given - the `ansible` ad-hoc
        # CLI's own TaskExecutor never passes one, and a single synthetic
        # ad-hoc task has no later play to ever observe a refresh anyway.
        #
        # A run with several merged sources re-merges all of them: real
        # re-reads every inventory source on refresh, so a host added to
        # ANY of them is visible to the next play.
        if (inv = @inventory)
          playbook_dir = @playbook_dir != "." ? @playbook_dir : nil
          if (sources = @inventory_sources) && sources.size > 1
            inv.reload_from!(InventoryParser.parse_sources(sources, playbook_dir).first)
            @hv_generation += 1
          elsif path = @inventory_path
            inv.reload_from!(InventoryParser.parse(path, playbook_dir))
            @hv_generation += 1
          end
        end
      else
        # Only clear_facts/flush_handlers/end_host/end_play/
        # clear_host_errors/noop/refresh_inventory parse (see
        # PlaybookParser.parse_meta_task), so clear_facts is the only
        # other action to dispatch on here. Confirmed via cli_spec.cr's
        # own pre-existing "reflects a register:/set_fact:/meta:
        # clear_facts... in another host's hostvars" spec:
        # ansible-playbook's clear_facts drops a plain (non-cacheable)
        # set_fact value too, not just gathered facts - so @set_facts
        # is cleared right alongside @facts to keep the two stores
        # consistent (a ghost @set_facts entry would otherwise keep
        # getting injected at the high tier after the clear).
        @facts[host.name].clear
        @set_facts[host.name].clear
        @set_fact_origins[host.name]?.try(&.clear)
        # Real's clear_facts calls the cache plugin's delete, so the
        # persisted entry goes too - otherwise the next play's seeding
        # from the fact cache would bring back what this cleared.
        FactCache.delete(host.name)
        @facts_dict_cache.delete(host.name)
        @hv_generation += 1
      end
    end

    # Real's linear strategy calls _execute_meta once per host, and each
    # call sends v2_playbook_on_task_start - so the actions its own
    # `pending_run_once = task._get_meta() not in (...)` exempts print one
    # TASK banner PER HOST (the run loop already printed the first; this
    # emits the repeats). The run_once-shaped actions (clear_facts,
    # clear_host_errors, end_play, end_batch, refresh_inventory) break the
    # host loop after the first host, so their single banner is right.
    # Under free/host_pinned the default callback prints no meta banner at
    # all (issue #1500) and a handler's banner belongs to HandlerRunner, so
    # both are exempt.
    private def emit_meta_repeat_banner(task : Task, host : Host) : Nil
      return if free_strategy?
      return unless meta_per_host_dispatch?(task)
      seen = (@meta_banner_hosts[task] ||= Set(String).new)
      if seen.empty?
        # The run loop's own banner was this task's first.
        seen << host.name
        return
      end
      return unless seen.add?(host.name)
      Krikri::OutputBanner.banner("TASK [#{render_task_display_label(task, host)}]")
      print_task_path(task)
    end

    # The meta actions real's linear strategy does NOT mark run_once -
    # exactly the ones it dispatches once per host (so one banner, one
    # META: line and one when: evaluation each). Every other action is
    # run_once: the strategy breaks its host loop after the first host,
    # so the action, its conditional and its skip line exist for that host
    # only however many hosts the play has.
    private def meta_per_host_dispatch?(task : Task) : Bool
      case task.meta_action
      when "noop", "reset_connection", "end_host", "role_complete", "flush_handlers", "end_role" then true
      else                                                                                            false
      end
    end

    # Real's flush_handlers branch raises AnsibleError("flush_handlers
    # cannot be used as a handler") when the host is already iterating
    # handlers - a run-level abort: the bare [ERROR] line on STDERR (no
    # Origin block), rc 1, no recap (issue #2633).
    private def abort_meta_handler_flush : Nil
      STDERR.puts "[ERROR]: flush_handlers cannot be used as a handler".colorize(:red)
      STDOUT.flush
      STDERR.flush
      Process.exit(1)
    end

    # The strategy-time action check, returning the recognized action.
    # Real's _execute_meta tests the action against its own elif chain
    # BEFORE any branch calls _evaluate_conditional, so an unrecognized
    # action aborts the run even when the task's own `when:` - or an
    # enclosing block's inherited one - would be false: the conditional
    # never gets a chance to skip the task (live-verified vs 2.21.6, a
    # `meta: flush_handlers_bogus` with `when: <false>` prints the TASK
    # banner then the invalid-action [ERROR], rc 1, with no skipping line
    # and no recap). Every path that can reach a meta: task therefore
    # validates BEFORE deciding whether it runs or skips - including the
    # skipped-block printer, which would otherwise print a skip line for
    # it.
    private def validate_meta_action(task : Task) : String
      action = task.meta_action
      return action if action && Krikri::PlaybookParser::SUPPORTED_META_ACTIONS.includes?(action)

      abort_invalid_meta_action(task, action || "None")
      action || "None"
    end

    # The strategy-time unknown-meta-action abort (see execute_meta's own
    # comment): the [ERROR] block goes to STDERR - banners already on
    # stdout - with the task's Origin (the task's own mapping position,
    # the origin Ansible's task-level errors carry), then the run stops with
    # rc 1 and no recap. Ansible's block closes with one blank line.
    # Process.exit rather than `exit`: this runs inside the executor's
    # per-task exception paths (including the --forks worker fiber's
    # generic rescue), which would swallow the ExitException `exit`
    # raises; both streams are flushed explicitly first.
    private def abort_invalid_meta_action(task : Task, action : String) : Nil
      STDERR.puts "[ERROR]: invalid meta action requested: #{action}".colorize(:red)
      path = task.source_file
      if path && task.source_line > 0 && File.file?(path)
        lines = File.read_lines(path)
        STDERR.puts origin_context_block(path, lines, task.source_line, task.source_col)
        STDERR.puts ""
      end
      STDOUT.flush
      STDERR.flush
      Process.exit(1)
    end
  end
end
