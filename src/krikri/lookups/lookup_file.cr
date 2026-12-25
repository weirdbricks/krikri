require "json"
require "../plugin_helpers/ansible_splitlines"
require "./fileglob_resolver"
require "../template_lookup_recursion"
require "../template_search_path_loader"

module Krikri
  module VariableSubstitutor
    # File-path-based lookups (file, pipe, template, dict, lines, fileglob,
    # ini/csvfile parsers, shared path resolution) - extracted verbatim from
    # expression_evaluator.cr (lookup-dispatch split).
    class ExpressionEvaluator
      private def evaluate_lookup_file(lookup_type : String?, parts : Array(String), kwargs : Array(String), query_mode : Bool = false) : String?
        # SECURITY NOTE (deliberate, compatibility-preserving): file/pipe/
        # env lookups read controller files, EXECUTE controller commands,
        # and read controller env vars with no gating beyond playbook
        # authorship - exactly Ansible's trust boundary (playbooks
        # are trusted input; an untrusted-author playbook is a lost game
        # in Ansible too). Not a defect to gate here; doing so would
        # break roles that legitimately use lookup('pipe', ...).
        case lookup_type
        when "file"
          lookup_terms_sequence(parts, kwargs, query_mode) { |term| lookup_file([parts[0], term], kwargs) }
        when "pipe"
          lookup_terms_sequence(parts, kwargs, query_mode) { |term| lookup_pipe([parts[0], term], kwargs) }
        when "template"
          # Ansible names the template lookup's deprecated options once,
          # before the plugin's own per-term loop runs.
          ResultDisplay.emit_template_lookup_option_deprecations(
            kwargs.map { |kwarg| kwarg.strip.partition('=').first.strip }
          )
          lookup_terms_sequence(parts, kwargs, query_mode) { |term| lookup_template([parts[0], term], kwargs) }
        when "password"
          # lookup('password', '/path/to/file [length=N chars=abc...]')
          # - Ansible's own password lookup plugin: generates a
          # random password ONCE and persists it to *path* (on the
          # CONTROLLER) so repeated runs/lookups return the SAME value;
          # any later run finds the file and just reads it back rather
          # than generating a new one. The whole argument is one
          # space-separated string (path first, then key=value options),
          # not comma-separated params like every other lookup type
          # here - matches Ansible's own free-form parsing for this
          # specific lookup.
          lookup_terms_sequence(parts, kwargs, query_mode) do |term|
            raw_arg = evaluate(term.strip)
            raw_arg.empty? ? "undefined" : evaluate_password_lookup(raw_arg, kwargs)
          end
        when "dict"
          lookup_dict(parts, kwargs, query_mode)
        end
      end

      # A plugin-declared BOOLEAN lookup option (`file`'s rstrip/lstrip) as
      # the string forms AnsibleModule's bool type accepts, plus the quoted
      # spellings a playbook writes inline. Missing/unparseable keeps the
      # option's own default.
      private def lookup_option_bool(kwargs : Array(String), key : String, default : Bool) : Bool
        raw = kwargs.find { |part| part.strip.downcase.starts_with?("#{key}=") }
        return default unless raw
        value = raw.split("=", 2)[1].strip
        if value.size >= 2 && ((value.starts_with?('\'') && value.ends_with?('\'')) || (value.starts_with?('"') && value.ends_with?('"')))
          value = value[1..-2]
        end
        case value.downcase
        when "false", "no", "0", "off" then false
        when "true", "yes", "1", "on"  then true
        else                                default
        end
      end

      private def lookup_file(parts : Array(String), kwargs : Array(String) = [] of String) : String
        # lookup('file', path) - reads a file's content from the
        # CONTROLLER (same controller-side rule as env/url/first_found
        # above). Ansible's file lookup declares `rstrip` (default True) and
        # `lstrip` (default False) and applies them to the decoded text, so
        # the DEFAULT answer strips ALL trailing whitespace - not just one
        # newline. A file ending in a blank line or with trailing spaces
        # used to keep them here (`chomp` removes one "\n" only), which
        # diverged from real for any lookup whose content the play
        # embeds in a config file or compares.
        #
        # A None term (the rerender's null-carry marker, issue #294) fails
        # the same way but WITHOUT collapsing to an empty path first:
        # ansible-core's find_file_in_search_path warns "Invalid request to
        # find a file that matches a \"null\" value" (live-verified vs
        # 2.19.11, after the Jinja-constant warning and before the task
        # failure) and the error names None plainly, not '-quoted.
        if parts[1]? == LOOKUP_NONE_TERM
          ResultDisplay.emit_display_warning("Invalid request to find a file that matches a \"null\" value")
          raise LookupPluginError.new("The lookup plugin 'file' failed: Unable to access the file None: File not found. Use -vvvvv to see paths searched.")
        end
        path = parts[1]?.try { |part| evaluate(part.strip) }
        return "undefined" unless path
        resolved_path = resolve_lookup_path(path)
        begin
          content = File.read(resolved_path)
          content = content.lstrip if lookup_option_bool(kwargs, "lstrip", false)
          content = content.rstrip if lookup_option_bool(kwargs, "rstrip", true)
          content
        rescue
          # Ansible's `file` lookup plugin RAISES when the file
          # can't be read ("Unable to access the file '<path>': File
          # not found"), failing the whole task's arg finalization
          # rather than continuing with a placeholder - unlike a
          # genuinely-undefined VARIABLE reference, which is lenient by
          # design elsewhere in this evaluator. Falling back to the
          # "undefined" sentinel here instead let a missing file's
          # literal text "undefined" get written straight into real
          # task output - found via andrewrothstein.ssh-user-keygen's
          # own `lookup('file', ssh_user_pubkey)` on a host with no
          # `~/.ssh/id_rsa.pub`: Ansible fails the task, this
          # engine wrote the string "undefined" into `~/.ssh/
          # authorized_keys` as if it were a real public key. Mirrors
          # the url lookup's own HTTP-failure raise just above (same
          # `rescue ex` in the executor turns this into "Finalization
          # of task args ... failed", matching Ansible's message
          # shape).
          raise LookupPluginError.new("The lookup plugin 'file' failed: Unable to access the file '#{path}': File not found. Use -vvvvv to see paths searched.")
        end
      end

      private def lookup_pipe(parts : Array(String), kwargs : Array(String) = [] of String) : String
        # lookup('pipe', command) - runs *command* via the shell ON
        # THE CONTROLLER (not the target - matches Ansible's own
        # pipe lookup plugin, which always executes locally) and
        # returns its stdout stripped of ALL trailing whitespace, like
        # ansible's pipe.py (`to_text(stdout).rstrip()`).
        command = parts[1]?.try { |part| evaluate(part.strip) }
        return "undefined" unless command
        output = IO::Memory.new
        status = Process.run("/bin/sh", ["-c", command], output: output, error: Process::Redirect::Close)
        # Ansible's pipe lookup RAISES on a non-zero exit code
        # ("lookup_plugin.pipe(%s) returned %d", raised regardless of
        # how much stdout the command already flushed - its own
        # pipe.py discards the captured output on the failure branch),
        # failing the task's arg finalization. The old lenient
        # "undefined" sentinel here let a failing `lookup('pipe',
        # 'ssh-keyscan ...')` (ajeleznov.manage-known-hosts, round
        # 90013: the scanned hostnames don't resolve) feed the literal
        # text "undefined" into known_hosts's `key:` as if it were a
        # real key, so the play ran seven tasks past Ansible's
        # hard stop. errors='ignore' - Ansible's generic lookup
        # error option, verified live against 2.19.4 (`lookup('pipe',
        # 'exit 7', errors='ignore')` renders empty rather than
        # failing) - keeps the old empty-result behavior.
        return "" if !status.success? && first_found_errors_ignore?(kwargs)
        raise PipeLookupError.new(
          "The lookup plugin 'pipe' failed: lookup_plugin.pipe(#{command}) returned #{status.exit_code}") unless status.success?
        # ansible's pipe.py appends `to_text(stdout).rstrip()`, so a
        # command printing a blank line or trailing spaces (printf
        # "x\n\n", printf "x  \t\n") yields just "x": `chomp` removed
        # only one trailing newline and returned "x\n"/"x  \t\n".
        output.to_s.rstrip
      rescue e : PipeLookupError
        raise e
      rescue
        "undefined"
      end

      # Ansible's template lookup search path (plugins/lookup/template.py):
      # the looked-up file's own directory first, then each
      # ansible_search_path entry as `<p>/templates` and `<p>`.
      private def template_lookup_loader(resolved_path : String) : TemplateSearchPathLoader
        paths = [File.dirname(File.expand_path(resolved_path))]
        if entries = @vars["ansible_search_path"]?.try(&.as_a?)
          entries.each do |entry|
            if dir = entry.as_s?
              paths << File.join(dir, "templates")
              paths << dir
            end
          end
        end
        TemplateSearchPathLoader.new(paths)
      end

      private def lookup_template(parts : Array(String), kwargs : Array(String)) : String
        # lookup('template', path[, template_vars=dict(...)]) - renders
        # a local (controller-side) `.j2` file through the same the Jinja engine
        # pipeline `template:` tasks use, against this expression's own
        # vars, and returns the rendered text with the template's own
        # trailing newlines kept (Ansible's template lookup keeps them;
        # see the reconciliation at the end of the render below).
        path = parts[1]?.try { |part| evaluate(part.strip) }
        return "undefined" unless path
        resolved_path = resolve_template_lookup_path(path)

        # Ansible's template lookup fails a file it cannot find, and
        # find_file_in_search_path warns "Unable to find '<term>' in
        # expected paths" before that decision, for every errors mode
        # (live-verified vs 2.19.11). The rescue-to-"undefined" below
        # stays for RENDER failures only - it used to swallow the
        # missing file too, so a strictly-expected lookup put the
        # literal "undefined" into the task arg instead of Ansible's
        # task failure (issue #248). Under the generic errors= option,
        # 'warn' and 'ignore' go on with a None result (warn merely
        # adds an error_as_warning line; [] under wantlist=True has no
        # meaning in this scalar evaluator, the empty render matches
        # lookup_pipe's ignore branch above).
        return missing_template_result(path, kwargs) unless File.exists?(resolved_path)

        # template_vars=dict(...) - Ansible's own template lookup
        # plugin merges this kwarg's dict into the vars available to
        # the rendered template, ON TOP of (never replacing) the
        # calling context's own vars - the whole point of the kwarg is
        # to hand the template a few extra values (bimdata.ferm's own
        # get_vars.j2, rendered 4 times with a different app_name:/
        # var_type: pair each time via this exact kwarg) without
        # requiring a Ansible variable of that name to exist.
        # Entirely ignored before - the template rendered with
        # `app_name`/`var_type` undefined, so its own `lookup('varnames',
        # '^' ~ app_name ~ ...)` pattern matched nothing regardless of
        # which of the 4 calls it was, silently producing an empty
        # result for all of them instead of each one's own distinct set.
        template_vars_part = kwargs.find(&.strip.starts_with?("template_vars="))
        render_vars = @vars
        if template_vars_part
          dict_expr = template_vars_part.strip.sub(/^template_vars=/, "")
          extra = render_via_jinja_value(dict_expr).try(&.as_h?)
          if extra && !extra.empty?
            render_vars = @vars.dup
            extra.each { |key, value| render_vars[key] = value }
          end
        end

        begin
          template_content = File.read(resolved_path)
          # A `#jinja2: key:value, ...` directive on the template's very
          # first line (Ansible's own per-template Jinja2 config
          # override) is metadata for the renderer, not template
          # content - Ansible strips it before rendering.
          # TemplateActionPlugin already does this for the `template:`
          # module; this lookup plugin never did, so the directive
          # leaked into the returned text as a literal "#jinja2: ..."
          # line - fatal for bimdata.ferm's own `| from_json` pipeline
          # right after this lookup (its own get_vars.j2 opens with
          # `#jinja2: lstrip_blocks: True`), which saw that line
          # prepended to the real JSON and raised "invalid JSON input".
          template_content = strip_jinja2_config_directive(template_content)

          # A template lookup file can include/extend/import sibling
          # templates; give the renderer the same search-path loader real
          # ansible's template lookup builds (template dir first, then
          # each ansible_search_path entry's templates/ and root).
          renderer = JinjaRenderer.new(render_vars, @decode, template_lookup_loader(resolved_path))
          # Ansible's template lookup keeps the template's trailing newlines
          # (live-verified vs ansible-core 2.19.11: a file holding exactly
          # "plain text\n" yields "plain text\n", and a role's loop item
          # built from a template file keeps its final "\n"). Jinja chomps
          # one of them when rendering, so put back whatever the source had
          # beyond the rendered result's own trailing newlines, the same
          # reconciliation the template: action uses.
          # ansible-core 2.19.11 attributes a play_hosts read deprecation
          # raised inside a lookup('template') render to the LOOKUP's
          # template file as Origin (path alone, no line/column), not to
          # the calling task param - registered on the fiber for the
          # render's variable reads to pick up (play_hosts_read_origin).
          VarSubstitutor.push_current_template_file(resolved_path)
          begin
            # Before the strict probe: real printed the hostvars-mediated
            # fact deprecation even when the render then failed, and the
            # probe raises without rendering.
            VarSubstitutor.emit_template_source_hostvars_fact_deprecations(template_content, render_vars)
            fail_template_render_undefined(template_content, render_vars, resolved_path)
            rendered = TemplateLookupRecursion.with_guard { renderer.render_strict!(template_content) }
          ensure
            VarSubstitutor.pop_current_template_file
          end
          missing = template_lookup_trailing_newlines(render_vars, template_content, rendered)
          rendered += "\n" * missing if !rendered.empty? && missing > 0
          rendered
        rescue e : UndefinedVariableError
          raise e
        rescue e : Krikri::FilterPluginError | Krikri::TestPluginError
          # A filter/test plugin's own runtime failure inside the rendered
          # file is ansible's hard task failure, not a render gap this
          # lookup may degrade to "undefined": Anthony25.kubernetes-ampache's
          # configmap.yml.j2 indents a null role default, and real stops
          # the calling loop on that entry with
          # "The filter plugin 'ansible.builtin.indent' failed: ...".
          raise e
        rescue e : KrikriJinja::TemplateError
          raise template_lookup_template_error(e, resolved_path)
        rescue e
          template_lookup_generic_failure(e, resolved_path)
        end
      end

      # A TemplateError raised while rendering the looked-up file: map the
      # recursion shapes to the template-origin chain (RC-001..RC-004) and
      # every other unhandled engine failure to TemplateLookupRenderError.
      private def template_lookup_template_error(error : KrikriJinja::TemplateError,
                                                 resolved_path : String?) : Exception
        if error.raw_message == TemplateLookupRecursion::MARKER
          return TemplateRenderUndefinedError.new(TemplateLookupRecursion::MESSAGE, File.expand_path(resolved_path || ""))
        end
        if VariableSubstitutor::Rerender.recursion_error?(error)
          return TemplateRenderUndefinedError.new(error.raw_message, File.expand_path(resolved_path || ""))
        end
        template_lookup_render_error(error, resolved_path)
      end

      private def template_lookup_generic_failure(error : Exception, resolved_path : String?) : String
        if VariableSubstitutor::Rerender.template_lookup_recursion?(error)
          raise TemplateRenderUndefinedError.new(TemplateLookupRecursion::MESSAGE, File.expand_path(resolved_path || ""))
        end
        # A template recursion (mutual-variable cycle) is never a render
        # gap this lookup may degrade to "undefined".
        VariableSubstitutor::Rerender.re_raise_recursion(error)
        "undefined"
      end

      private def template_lookup_render_error(error : KrikriJinja::TemplateError,
                                               resolved_path : String?) : TemplateLookupRenderError
        TemplateLookupRenderError.new(error.raw_message,
          File.expand_path(resolved_path || ""),
          Krikri.undefined_message_blamed_name(error.raw_message))
      end

      # How many trailing newlines the rendered template still needs. Real's
      # template lookup returns the render's NATIVE value when the whole file
      # is a single Jinja expression (`{{ 1 + 1 }}` is the int 2,
      # `{{ [1,2] }}` a list, `{{ true }}` a bool, `{{ none }}` None), and
      # only a STRING result keeps the source's trailing newline (issue
      # #2859). whole_span_structured is the same single-expression
      # native-value path set_fact values take; a template whose span calls a
      # lookup/query is left to the text render so the call never runs twice.
      private def template_lookup_trailing_newlines(render_vars : Hash(String, JSON::Any),
                                                    template_content : String, rendered : String) : Int32
        unless template_content.includes?("lookup(") || template_content.includes?("query(")
          native = VariableSubstitutor::Rerender.whole_span_structured(render_vars, template_content)
          return 0 if native && !native.as_s?
        end
        (template_content.size - template_content.rstrip('\n').size) - (rendered.size - rendered.rstrip('\n').size)
      end

      # The template lookup's engine is STRICT-undefined (ansible-core
      # 2.21's template.py templates through `_engine.template` with no
      # lenient override), so a file that reads a variable nothing defines
      # fails the calling task. Anthony25.kubernetes-netbox's
      # configmap.yml.j2 reads an undefined
      # `kubernetes_netbox_cors_origin_whitelist` and real ansible stops
      # there, while the lenient render silently wrote an empty value into
      # the loop item. The strict probe re-renders once and reports exactly
      # the undefined ansible names, without turning an evaluator
      # capability gap into a task failure.
      private def fail_template_render_undefined(template_content : String, render_vars : Hash(String, JSON::Any), resolved_path : String) : Nil
        return if Krikri.probe_has_side_effecting_call?(template_content)
        if failure = JinjaRenderer.strict_render_undefined_failure(template_content, render_vars)
          raise TemplateRenderUndefinedError.new(failure.message, resolved_path, failure.blamed_name)
        end
      end

      # A `#jinja2: key:value, ...` directive on the template's very
      # first line (Ansible's own per-template Jinja2 config
      # override) is metadata for the renderer, not template
      # content - Ansible strips it before rendering.
      # TemplateActionPlugin already does this for the `template:`
      # module; this lookup plugin never did, so the directive
      # leaked into the returned text as a literal "#jinja2: ..."
      # line - fatal for bimdata.ferm's own `| from_json` pipeline
      # right after this lookup (its own get_vars.j2 opens with
      # `#jinja2: lstrip_blocks: True`), which saw that line
      # prepended to the real JSON and raised "invalid JSON input".
      private def strip_jinja2_config_directive(template_content : String) : String
        first_line_end = template_content.index('\n')
        first_line = first_line_end ? template_content[0...first_line_end] : template_content
        if first_line.strip.starts_with?("#jinja2:")
          first_line_end ? template_content[(first_line_end + 1)..] : ""
        else
          template_content
        end
      end

      # Ansible's template lookup fails a file it cannot find, and
      # find_file_in_search_path warns "Unable to find '<term>' in
      # expected paths" before that decision, for every errors mode
      # (live-verified vs 2.19.11). Render failures keep their
      # rescue-to-"undefined" in lookup_template - that rescue used to
      # swallow the missing file too, so a strictly-expected lookup put
      # the literal "undefined" into the task arg instead of Ansible's
      # task failure (issue #248). Under the generic errors= option,
      # 'warn' and 'ignore' go on with a None result (warn merely
      # adds an error_as_warning line; [] under wantlist=True has no
      # meaning in this scalar evaluator, the empty render matches
      # lookup_pipe's ignore branch above); this helper returns ""
      # for those and raises for everything else.
      private def missing_template_result(path : String, kwargs : Array(String)) : String
        ResultDisplay.emit_display_warning(
          "Unable to find '#{path}' in expected paths (use -vvvvv to see paths)"
        )
        mode = kwargs.find(&.strip.starts_with?("errors=")).try do |kwarg|
          kwarg.strip.partition('=').last.strip.delete("'\"").downcase
        end
        if mode == "warn"
          ResultDisplay.emit_display_warning(
            "An error occurred while running the lookup plugin 'template': the template file #{path} could not be found for the lookup"
          )
          return ""
        elsif mode == "ignore"
          return ""
        end
        # template.py raises with the term AS GIVEN ("the template
        # file %s could not be found for the lookup" % term, never
        # the role-joined search candidate; live-verified 2.19.11)
        # and the generic wrapper prefixes "The lookup plugin
        # 'template' failed: ..." - the same typed LookupError the
        # cartesian raise rides as a hard task failure.
        raise Krikri::PythonLookupRunner::LookupError.new(
          "The lookup plugin 'template' failed: the template file #{path} could not be found for the lookup"
        )
      end

      private def lookup_dict(parts : Array(String), kwargs : Array(String), query_mode : Bool = false) : String
        # lookup('dict', {'a': 1, 'b': 2}) - Ansible's own dict
        # lookup plugin: one dict term in, a list of {key:, value:}
        # dicts out (one per top-level key) - identical shape to the
        # dict2items filter. Stays real JSON array text (not Ansible's
        # own default comma-joined-scalar behavior) for every
        # multi-key dict - these list-producing lookups are almost
        # always consumed as a loop: source or piped through | list/|
        # flatten, both of which need a real array, not joined text.
        # The single-key exception is #lookup_single_element_result:
        # ansible's _invoke_lookup unwraps a length-1 non-string result
        # even here (issue #698), and every {key:, value:} dict is
        # non-string - so a plain lookup() of a one-key dict yields
        # that one dict, exactly as Ansible does.
        source = parts[1..].map { |part| evaluate_lookup_term(part.strip) }
        rows = [] of JSON::Any
        source.each do |term|
          dict = term.as_h?
          unless dict
            # dict.py raises for every non-Mapping term ("the 'dict'
            # lookup plugin expects a dictionary, got 'x' of type
            # <class 'str'>"), failing the task; the old
            # `return "undefined"` sentinel let it succeed with no rows
            # (issue #2752).
            raise PythonLookupRunner::LookupError.new(
              "The lookup plugin 'dict' failed: the 'dict' lookup plugin expects a dictionary, got '#{lookup_python_str(term)}' of type #{lookup_python_type(term)})"
            )
          end
          dict.each { |key, value| rows << JSON::Any.new({"key" => JSON::Any.new(key), "value" => value}) }
        end
        lookup_single_element_result(rows, kwargs, query_mode)
      end

      # Python's str() for a dict-lookup term's error text: containers
      # render as their repr (str(list) is repr(list) in Python), a bool
      # as True/False and a missing value as None.
      private def lookup_python_str(value : JSON::Any) : String
        case raw = value.raw
        when Nil         then "None"
        when Bool        then raw ? "True" : "False"
        when Array, Hash then @lookup.python_repr(value)
        when String      then raw
        else                  raw.to_s
        end
      end

      # `type(term)` as dict.py interpolates it. A lookup term reaches a
      # plugin as one of ansible's lazy containers, so a list term names
      # the concrete lazy class (live-verified vs 2.21.6).
      private def lookup_python_type(value : JSON::Any) : String
        return "<class 'ansible._internal._templating._lazy_containers._AnsibleLazyTemplateList'>" if value.raw.is_a?(Array)
        "<class '#{lookup_python_type_name(value)}'>"
      end

      # The `__name__` of the Python type a term would have: what
      # together/nested's "object is not iterable" TypeError prints.
      private def lookup_python_type_name(value : JSON::Any) : String
        case value.raw
        when String  then "str"
        when Int64   then "int"
        when Float64 then "float"
        when Bool    then "bool"
        when Nil     then "NoneType"
        when Array   then "list"
        when Hash    then "dict"
        else              "object"
        end
      end

      private def lookup_lines(parts : Array(String), kwargs : Array(String) = [] of String, query_mode : Bool = false) : String
        # lookup('lines', command) - Ansible's own lines lookup:
        # runs *command* on the CONTROLLER (same as pipe above) but
        # returns its output SPLIT into a list of lines, not one
        # joined string.
        command = parts[1]?.try { |part| evaluate(part.strip) }
        return "undefined" unless command
        begin
          output = IO::Memory.new
          status = Process.run("/bin/sh", ["-c", command], output: output, error: Process::Redirect::Close)
          # Ansible's own lines.py RAISES on a non-zero exit code
          # ("lookup_plugin.lines(%s) returned %d"), failing the task
          # exactly like pipe above - the old lenient "undefined"
          # sentinel let a failing command degrade to the generic
          # loop-source failure (or literal "undefined" text) instead
          # of ansible's hard task failure.
          return "" if !status.success? && first_found_errors_ignore?(kwargs)
          raise PythonLookupRunner::LookupError.new(
            "The lookup plugin 'lines' failed: lookup_plugin.lines(#{command}) returned #{status.exit_code}") unless status.success?
          # One entry per line: a plain lookup() comma-joins them, query()/
          # wantlist=True keep the list (a scalar lookup used to hand the
          # whole list to its consumer). splitlines() keeps interior blank
          # lines as "" entries; only its final terminator is dropped.
          lookup_scalar_result(
            Krikri::PluginHelpers::AnsibleSplitlines.split(output.to_s).map { |line| JSON::Any.new(line) },
            kwargs, query_mode)
        rescue e : PythonLookupRunner::LookupError
          raise e
        rescue
          "undefined"
        end
      end

      # lookup('ansible.builtin.fileglob', pattern, wantlist=True) - the
      # FUNCTION-call form of the same lookup already handled as a
      # FILTER in FilterEngine (`map('fileglob')`) - Ansible
      # returns the list of existing files matching the glob (empty
      # list, not an error, when none match). Entirely unimplemented
      # here before - fell through every case to the "undefined"
      # fallback, and `"undefined" | length > 0` is true (a 9-char
      # string), so a per-loop-item `when: lookup('ansible.builtin.
      # fileglob', role_path ~ '/vars/' ~ item, wantlist=True) | length >
      # 0` guard meant to skip a nonexistent vars file (PowerDNS.pdns's
      # own "OS-specific variables, generic to specific" idiom) always
      # evaluated true instead, running `include_vars:` on a file that
      # doesn't exist and failing the whole task where Ansible just
      # skips it. Pulled out of #evaluate_lookup_list's own case dispatch
      # to keep that method's cyclomatic complexity under the repo's
      # threshold - purely a split, no behavior change.
      private def evaluate_lookup_fileglob(parts : Array(String), kwargs : Array(String), query_mode : Bool = false) : String
        # The pattern is NOT globbed against the process CWD: Ansible's
        # fileglob lookup dwims it through the task's own search stack
        # (ansible.plugins.lookup.fileglob plus DataLoader#path_dwim_
        # relative_stack, live-verified against 2.21.6: from a role task,
        # 'tasks/*.yml' finds <role>/tasks/*.yml, 'vars/*.yml' finds
        # <role>/vars/*.yml, a bare 'c.yml' finds <role>/c.yml, and an
        # unmatched name falls through to the play dir). pluggero.
        # common_pkgs and pluggero.user_setup both drive `include_tasks:`
        # through `lookup('ansible.builtin.fileglob', 'tasks/*.yml').
        # split(',') | reject(...) | sort` - globbed against the CWD the
        # list came back empty, so the whole loop collapsed to one
        # skipped task where Ansible expands it into the role's per-play
        # task files. FileglobResolver owns the exact rule a term's shape
        # selects: a dir term resolves to the FIRST existing directory on
        # the stack and globs only there, a bare name tries <p>/files then
        # <p> per ansible_search_path entry and stops at the first root
        # with a match (issue #2797). Every term contributes in order, as
        # the plugin's own per-term ret.extend does.
        search_path = @vars["ansible_search_path"]?.try(&.as_a?).try(&.compact_map(&.as_s?)) || [] of String
        role_path = @vars["role_path"]?.try(&.as_s?)
        basedir = @vars["playbook_dir"]?.try(&.as_s?) || Dir.current
        matches = [] of String
        parts[1..].each do |part|
          matches.concat(Krikri::FileglobResolver.matches(evaluate(part.strip), search_path, role_path, basedir))
        end
        fileglob_result(matches.to_json, kwargs, query_mode)
      end

      # The fileglob plugin returns a LIST of matching paths: a plain
      # lookup() comma-joins it into one string (the `.split(',')` idiom
      # the roles rely on), query()/wantlist=True keep the list.
      private def fileglob_result(found_json : String, kwargs : Array(String), query_mode : Bool) : String
        lookup_scalar_result((JSON.parse(found_json).as_a? || [] of JSON::Any), kwargs, query_mode)
      end

      private def evaluate_lookup_file_parsers(lookup_type : String?, parts : Array(String),
                                               kwargs : Array(String), query_mode : Bool = false) : String?
        case lookup_type
        when "csvfile"
          # lookup('csvfile', 'key file=data.csv delimiter=, col=1') -
          # Ansible's own csvfile lookup: TAB-delimited by default, one
          # value per term, the term's leading words the search key.
          terms = parts[1..].map { |part| evaluate(part.strip) }
          return "undefined" if terms.empty?
          evaluate_csvfile_lookup(terms, kwargs, query_mode)
        when "ini"
          # lookup('ini', 'value section=section1 file=file.ini') -
          # Ansible's own ini lookup: configparser semantics, one value
          # per term, every documented option passed through.
          terms = parts[1..].map { |part| evaluate(part.strip) }
          return "undefined" if terms.empty?
          evaluate_ini_lookup(terms, kwargs, query_mode)
        when "unvault"
          # lookup('unvault', 'path/to/vaultfile') - Ansible's own
          # unvault lookup: decrypts a vault-encrypted FILE (on the
          # controller) using the RUN's own configured vault secret
          # (Vault.password, set once from --vault-password-file/
          # --ask-vault-pass) - distinct from the `unvault` FILTER
          # above, which takes an explicit secret as a filter argument
          # instead.
          #
          # The plugin only READS the file (`get_text_file_contents`), so
          # a file that is not vault-armored comes back verbatim even with
          # no secret configured at all; demanding a password up front
          # made `lookup('unvault', 'files/plain.yml')` answer nothing
          # where real renders the file's text unchanged (issue #2861).
          path = parts[1]?.try { |part| evaluate(part.strip) }
          return "undefined" unless path
          begin
            content = File.read(resolve_lookup_path(path))
            if Vault.encrypted?(content)
              password = Vault.password
              return "undefined" unless password
              Vault.decrypt(content, password)
            else
              content
            end
          rescue
            "undefined"
          end
        else
          # Reached only by lookup types with no handler above AND no
          # role-local/playbook-adjacent `lookup_plugins/<name>.py`
          # (evaluate_custom_python_lookup got the custom ones first).
          # Previously this branch also swallowed the custom Python
          # plugins themselves, silently degrading every role shipping
          # one (manala.cron's own manala_cron_files_env.py) to
          # "undefined".
          # (No handler above matches: fall through with nil.)
        end
      end

      # lookup('file'|'template'|'password', path) all name a CONTROLLER-side
      # path that - inside a role - Ansible resolves through
      # find_file_in_search_path's probe order over the task's own search
      # stack: the role root probes `<role>/files/<term>` first, then
      # `<role>/<term>` directly, and the stack also carries the directory
      # of the task file doing the lookup (roles/<r>/tasks/ for an
      # ordinary role task). The `files/` prefix is a SEARCH HINT, not
      # something forcibly prepended to every relative term - a caller's own
      # relative path that already contains enough subdirectory components
      # (e.g. ansible-lockdown.windows_11_cis's vars/main.yml doing
      # `lookup('file', './templates/banner.txt')` against a file that lives
      # at the role root's templates/, round 900733) resolves under the role
      # root itself in ansible-playbook, and a bare filename that only
      # exists in the role's tasks/ dir resolves there (pgvillage.linux,
      # issue #308: `query('file', 'os-specifics-Debian.yml')` found the
      # role's own tasks file in real, where files/-forced resolution
      # returned None). Probing files/-prefixed first
      # keeps the conventional bare-filename case (`lookup('file', 'foo.txt')`
      # -> `<role>/files/foo.txt`) identical to its previous behavior; the
      # root/tasks probes only fire where their candidate exists and the
      # files/ one missed. An absolute path passes through unchanged; a
      # relative one outside any role context falls back to the loader
      # basedir's own probe (see #basedir_candidates).
      private def resolve_lookup_path(path : String) : String
        # expanduser-before-search is Ansible's own order (see
        # LookupPlugins.expand_home) - without it a `~/...` term fell
        # through to the role-relative search and 404'd (issue #52).
        path = LookupPlugins.expand_home(path)
        return path if path.starts_with?('/')
        role_path = @vars["role_path"]?.try(&.as_s?)
        candidates = [] of String
        if role_path
          candidates = [
            File.join(role_path, "files", path),
            File.join(role_path, path),
            File.join(role_path, "tasks", path),
          ]
        end
        candidates.concat(basedir_candidates(path, "files"))
        candidates.find { |candidate| File.exists?(candidate) } || role_path.try { |dir| File.join(dir, path) } || path
      end

      # path_dwim_relative_stack always appends the loader basedir as the
      # last resort, probing it with the lookup's dirname (`files` for the
      # file lookup, `templates` for the template one) and without it. A
      # play-level (non-role) lookup has no role stack at all, so this is
      # its only search root: a relative term resolves beside the file that
      # DEFINED the play, not against the process cwd (issue #2855). The
      # dirname form is skipped when the term already spells it, exactly as
      # real does.
      private def basedir_candidates(path : String, dirname : String) : Array(String)
        basedir = @vars["playbook_dir"]?.try(&.as_s?)
        return [] of String unless basedir
        candidates = [] of String
        candidates << File.join(basedir, dirname, path) unless path.split('/')[0] == dirname
        candidates << File.join(basedir, path)
        candidates
      end

      # The template lookup's own search, mirroring real
      # find_file_in_search_path(variables, 'templates', term): the
      # role's templates/ dir FIRST, then files/, then the role root, and
      # the loader basedir last (see #basedir_candidates).
      # resolve_lookup_path above (files/-first) is correct for the file
      # lookup but left lookup('template', 'redis.conf.j2') unable to
      # see the role's own template - its missing-file rescue then
      # yielded the literal "undefined" that blockinfile wrote into
      # /etc/redis/redis.conf (hifis.redis, round 1300014).
      private def resolve_template_lookup_path(path : String) : String
        # Same expanduser-before-search rule as resolve_lookup_path above.
        path = LookupPlugins.expand_home(path)
        return path if path.starts_with?('/')
        role_path = @vars["role_path"]?.try(&.as_s?)
        candidates = [] of String
        if role_path
          candidates = [
            File.join(role_path, "templates", path),
            File.join(role_path, "files", path),
            File.join(role_path, path),
          ]
        end
        candidates.concat(basedir_candidates(path, "templates"))
        candidates.find { |candidate| File.exists?(candidate) } || role_path.try { |dir| File.join(dir, path) } || path
      end
    end
  end
end
