require "json"
require "krikri-jinja/krikri_jinja"
require "./krikri_jinja_filters"
require "./variable_substitutor/omit_value"
require "./jinja_datetime"
require "./param_sentinels"
require "./needle_lookup"
require "./jinja_host_context"
require "./template_search_path_loader"
require "./surrogate_escape"
require "./base_action_plugin"
require "./vault"
require "./local_tmp"
require "./template_syntax_error_text"
require "./template_render_failure"
require "./unknown_filter"
require "./lookup_replay"
require "./engine_plugin_argument_error"
require "./plugin_helpers/python_codecs"
require "./plugin_helpers/text_file_io"
require "./plugin_helpers/template_directives"
require "./plugin_helpers/template_metadata"

module Krikri
  # Template Action Plugin
  # Runs on CONTROLLER to read and render Jinja2 templates
  # Then sends rendered content to remote host

  class TemplateActionPlugin < ActionPlugin
    # Task params whose non-string YAML literal must keep its native type
    # (see execute's demotion loop).
    NATIVE_PARAM_KEYS = ["src", "dest", "output_encoding"]

    # Stand-in for newlines produced by expression values while template
    # source newlines are normalized: Jinja's lexer only normalizes TOKEN_DATA
    # and string literals, so a variable value's own line endings must survive
    # the post-render newline_sequence pass byte-for-byte.
    NEWLINE_MARK = TemplateNewlineMarkEscape::MARK

    # template.py's ensure_type(value, 'string') option list, checked before
    # any src lookup or rendering runs.
    STRING_OPTIONS = {"src", "dest", "state", "newline_sequence",
                      "variable_start_string", "variable_end_string",
                      "block_start_string", "block_end_string",
                      "comment_start_string", "comment_end_string"}

    # ensure_type(value, 'string') accepts bool/int/float (converted with
    # str()) and str, and raises ValueError for any other native type with
    # the value's Python repr (issue #3628).
    private def ensure_type_string_failure : ActionResult?
      STRING_OPTIONS.each do |key|
        value = @params[key]?
        next unless value
        native = if members = Krikri.non_string_list_members(value)
                   JSON::Any.new(members)
                 else
                   Krikri.non_string_scalar(value)
                 end
        next unless native
        detail = case raw = native.raw
                 when String
                   if dt = Krikri.datetime_wire_info(raw)
                     "Invalid value provided for 'string': #{dt[:py_repr]}"
                   end
                 when Array, Hash
                   "Invalid value provided for 'string': #{Krikri::ResultDisplay.python_repr(native)}"
                 end
        return ActionResult.crash_failure(detail) if detail
      end
      nil
    end

    @render_error : String? = nil

    # Mark in the render's lookup replay just before the evaluation that
    # failed, so the membership-wording probe replays its lookups instead
    # of running them again.
    @render_lookup_mark : Int32? = nil

    # Set alongside @render_error when the render failed with the engine's
    # Undefined kind: real 2.19.11 propagates AnsibleUndefinedVariable out
    # of the template action as the task failure's bare msg - "Task failed:
    # 'bind_addr' is undefined" (live-verified, round 5300003
    # wasilak.centos-hashiui's chain-undefined template var) - with NO
    # "Failed to render template" wrapper and no line prefix.
    @render_error_undefined : Bool = false

    # Set alongside @render_error when the render died on Python's own type
    # rules inside the engine - an iteration TypeError (`{% for x in v %}`
    # over a defined-but-null var, issue #274) or a membership one
    # (`{% if 'k' in v %}`, issue #2427). Real 2.19.11 lets the TypeError
    # unwind uncaught, carrying the value's PYTHON type name: "Task failed:
    # Error rendering template: 'NoneType' object is not iterable"
    # (live-verified, issue #274), the [ERROR] block's cause pointing at
    # the template FILE's Origin, path only, no line/column. Holds
    # Krikri.template_type_error_wording's full cause wording (nil when it
    # cannot state the Python name with certainty), or the bare raw_message
    # of an unhandled engine TemplateError or a lookup('template') failure
    # that takes the same crash shape.
    @render_error_type_error : String? = nil

    # Overrides the caused-by Origin for a render failure whose cause lives
    # in another template FILE: a lookup('template') inside this template
    # unwinds with that looked-up file as its Origin (WS-032).
    @render_error_type_origin : String? = nil

    # Set alongside @render_error when the render died inside a TEST plugin
    # (diodonfrost.ssh_hardening's sshd_config.j2 `is version(...)`,
    # issue #2511): real's Jinja layer lets the plugin's own exception
    # unwind out of the action plugin UNCAUGHT, so the task prints the
    # crash shape with the plugin wrapper as its caused-by stanza, Origin
    # the template FILE. Holds the wrapper stanza real prints (period
    # included); the fatal msg flattens it with the cause below - see
    # PluginFailure#split_chain.
    @render_error_plugin_failure : String? = nil

    # The wrapper's own cause when the plugin raised it from inside a
    # Python `except` block (the version test's "Version comparison
    # failed: ..."): real's Display walks the exception chain, so it
    # becomes one more [ERROR] record after the wrapper (live-verified vs
    # 2.21.6, issue #1365). nil for a cause the plugin raised directly.
    @render_error_plugin_cause : String? = nil
    @render_error_plugin_cause_origin : String? = nil
    @render_error_plugin_cause_help : String? = nil

    # Set alongside @render_error when the render produced a Python object
    # ansible's variable-storage conversion refuses (a bound method, or the
    # `undef` function): the crash shape chains "Error rendering template."
    # at the template file and then the storage message with the object's
    # repr under `Origin: <unknown>` (issues #2806 and #2815, live-verified
    # vs 2.21.6). Holds {type name, repr}.
    @render_error_storage : {String, String}? = nil

    # Set alongside @render_error when the render died with the engine's
    # unknown-FILTER error ("unknown filter \"x\""): real 2.19.11 fails
    # an unknown filter name inside a template FILE at template COMPILE
    # time, as an uncaught TemplateAssertionError - "Task failed: Syntax
    # error in template: No filter named 'x'." with the [ERROR] block's
    # cause pointed at the template file itself (live-verified vs
    # 2.19.11 on the bersace.dockerdns shape, issue #335) - NOT the
    # generic "Failed to render template" wording the other render
    # failures take. Holds the full cause wording.
    @render_error_unknown_filter : String? = nil

    # The template line of that unknown filter. Real tags the crash with the
    # template file as Origin and, because the tag carries no line of its
    # own, replaces it with the Jinja syntax error's line_num and clears
    # col_num (see _jinja_bits.create_template_error) - so the [ERROR] block
    # prints `Origin: <file>:<line>` plus the excerpt and a full-line caret
    # run, NOT the bodyless `Origin: <file>` every other template crash
    # carries (live-verified vs 2.21.6, issue #1988).
    @render_error_unknown_filter_line : Int32? = nil

    # Set alongside @render_error when the render died in the VAR pre-render
    # (prepare_template_vars_json) with an unknown filter inside a variable's
    # own value: real 2.19.11 compiles the value when the template reads it,
    # so the same uncaught TemplateAssertionError crash shape as a
    # template-file filter name applies (issue #709) - but the chain's inner
    # Origin is the variable's DEFINITION (like the {% do %} case, issue
    # #322), not the template file.
    @render_error_unknown_var_filter : Bool = false

    # Set alongside @render_error when the render died resolving a lookup
    # inside a VALUE the template read: real's Jinja layer lets the
    # lookup's exception unwind out of the template action UNCAUGHT, so
    # the failure takes the crash shape - "Task failed: The lookup plugin
    # 'x' was not found." with the [ERROR] block's cause pointed at the
    # template FILE (live-verified vs 2.21.6, issue #1531) - not the
    # generic "Failed to render template" wording. Holds the bare cause
    # wording.
    @render_error_lookup : String? = nil

    # Set instead of @render_error when the template FILE does not
    # COMPILE. Real hands the source to its Jinja environment, so a syntax
    # error is an uncaught TemplateSyntaxError - "Task failed: Syntax error
    # in template: expected token ',', got 'default_ipv4'" - and the
    # [ERROR] block's cause points at the template file at the parser's
    # line with the 2-line excerpt and a full-line caret run, not at the
    # generic "Failed to render template" wording (live-verified vs 2.21.6,
    # issue #2109). Holds the full cause wording.
    @render_error_template_syntax : String? = nil

    # The template line that compile failure was tagged with - the crash's
    # inner Origin (see @render_error_template_syntax).
    @render_error_template_syntax_line : Int32? = nil

    # Set when this render could not resolve an `{% include %}`/
    # `{% import %}`/`{% extends %}` name anywhere on Ansible's template
    # search path. Jinja2's FileSystemLoader raises TemplateNotFound whose
    # TEXT lists every path it tried ("'x.j2' not found in search paths:
    # '/p/templates', '/p', ..."), real wraps that as "Error rendering
    # template: <text>", and the [ERROR] block's cause points at the
    # TEMPLATE file - so the wording is built here, from the loader that
    # actually tried those paths (see #template_missing_wording).
    @render_error_template_missing : String? = nil

    # The search-path loader this render's engine resolves includes
    # through, kept so a not-found include can name the paths it tried.
    @template_loader : TemplateSearchPathLoader? = nil

    # Set when the template's own leading `#jinja2:` directive line
    # failed Ansible's literal_eval/type validation (see
    # PluginHelpers::TemplateDirectives.parse): the crash's Origin is the TEMPLATE
    # file, not the task's YAML, so it travels separately from
    # @render_error (crash_failure's #error_origin).
    @directive_error : String? = nil

    # The lexer options this render parsed its template with. The include
    # files it loaded live on @template_loader (see
    # TemplateSearchPathLoader#resolved_templates); the fact-read probe
    # re-parses them to attribute their reads to this file's templating
    # operation (issue #1603).
    @render_lexer_options : KrikriJinja::LexerOptions? = nil

    # Raw trim_blocks/lstrip_blocks values from before execute's param
    # demotion, so their native YAML types (e.g. 1.0) still reach Ansible's
    # boolean(strict=False) predicate instead of its demoted string text.
    @trim_blocks_param : String? = nil
    @lstrip_blocks_param : String? = nil

    def execute : ActionResult
      if failure = ensure_type_string_failure
        return failure
      end
      @trim_blocks_param = @params["trim_blocks"]?
      @lstrip_blocks_param = @params["lstrip_blocks"]?
      # The parser's non-string-literal markers (NON_STRING_PARAM_PREFIX)
      # arrive intact here (execute_action deliberately exempts template:)
      # because the src/dest/output_encoding conversions need the native
      # type (src is coerced through Python str() here; dest rides the
      # marker to the plugin binary, which applies the same coercion, and
      # output_encoding is read through Ansible's own `or 'utf-8'` fallback
      # plus its encode() type crash - see template_output_encoding).
      # Every OTHER param is demoted back to its plain string first, so the
      # Jinja knob bools (`trim_blocks: true`) and strings see exactly the
      # text they always did - the same contract BasePlugin's param parse
      # gives the plugin binaries.
      demoted = Hash(String, String).new
      @params.each do |key, value|
        if !NATIVE_PARAM_KEYS.includes?(key) && (native = Krikri.non_string_scalar(value))
          demoted[key] = Krikri.non_string_param_text(native)
        else
          demoted[key] = value
        end
      end
      @params = demoted

      # newline_sequence: template-only param (Ansible strips it from
      # the module args - it is consumed HERE, on the controller, by the
      # Jinja environment). Default "\n"; the three documented values are
      # accepted, including their YAML-escaped literal forms ("\\n" typed
      # with a backslash, which YAML/CLI quoting can hand over as a
      # literal two-character string - Ansible's own
      # wrong_sequences normalization), anything else fails the task with
      # Ansible's exact message before any template is touched
      # (live-verified against ansible-core 2.19.4; the 2.19.11 bytes
      # carry REAL control characters - the Python source literal
      # "\n, \r or \r\n" - and Ansible's error pipeline .strip()s the
      # message, dropping the trailing " \r\n", which is what both the
      # [ERROR] block and the fatal JSON then show).
      # `.presence` is deliberately NOT used on the raw value: it treats
      # a whitespace-only string as unset, and "\r"/"\r\n" are ALL
      # whitespace - newline_sequence: "\r\n" silently fell back to the
      # "\n" default and the CRLF conversion never ran. Only a missing
      # key means "use the default": Ansible's `args.get(..., default)`
      # keeps an explicit empty string, which then fails the allowed-value
      # check like any other invalid value.
      raw_sequence = @params["newline_sequence"]?
      newline_sequence = raw_sequence.nil? ? "\n" : raw_sequence
      case newline_sequence
      when "\\n"    then newline_sequence = "\n"
      when "\\r"    then newline_sequence = "\r"
      when "\\r\\n" then newline_sequence = "\r\n"
      end
      unless ["\n", "\r", "\r\n"].includes?(newline_sequence)
        return ActionResult.failure("newline_sequence needs to be one of: \n, \r or", raised_exception: true)
      end

      # Get source template path
      src = @params["src"]?
      unless src
        return ActionResult.failure("Missing required parameter: src", raised_exception: true)
      end

      # A non-string YAML literal src (`src: true`) is coerced through
      # Python str() by Ansible's action plugin before the search - bools
      # render as "True"/"False" (live-verified: real searches for a file
      # literally named "True"), so a bare `src: true` must look for
      # "True", not the YAML text "true" (see NON_STRING_PARAM_PREFIX).
      if native = Krikri.non_string_scalar(src)
        src = Krikri.python_str_scalar(native)
      end
      metadata_src = src
      metadata_dest = template_metadata_dest

      # Ansible's own _find_needle/copy action wording for a missing
      # source: a RELATIVE src reports the full searched-paths list (the
      # task's search stack plus the playbook basedir, see NeedleLookup),
      # an absolute one reports no list at all (Ansible's absolute branch
      # never populates one) - both live-verified against 2.19.11.
      resolved_src, candidates = resolve_controller_src(src)
      unless resolved_src
        return ActionResult.failure(Krikri::NeedleLookup.not_found_message(src, candidates), raised_exception: true)
      end
      src = resolved_src

      # Ansible's template action plugin resolves `mode: preserve` against
      # the CONTROLLER template source before handing the task to copy:
      # `'0%03o' % stat.S_IMODE(os.stat(source).st_mode)` (template.py:
      # 97-99). Forwarding the literal "preserve" leaves the module's mode
      # parser unable to match it, so a 0600 secret template lands at the
      # creation mode (0666 & ~umask) instead of the source's own bits.
      if @params["mode"]? == "preserve"
        stat = uninitialized LibC::Stat
        if LibC.stat(src, pointerof(stat)) == 0
          bits = (stat.st_mode & 0o7777).to_i32
          @params["mode"] = "0#{bits.to_s(8).rjust(3, '0')}"
        end
      end

      # Read template content
      begin
        template_bytes = File.open(src, "rb", &.getb_to_end)
      rescue ex
        # Ansible's template action reads the source through
        # _loader._get_file_contents, whose OSError wrapper is an uncaught
        # task crash: "Task failed: " prefix, Python's [Errno N] wording,
        # and the TASK as Origin (EACCES, EISDIR, and the rest alike).
        if (error = ex.as?(IO::Error)) && (errno = error.os_error)
          detail = "An error occurred while trying to read the file '#{src}': " \
                   "[Errno #{errno.value}] #{errno.message || "Unknown error"}: '#{src}'"
          return ActionResult.crash_failure(detail)
        end
        return ActionResult.failure("Failed to read template file: #{ex.message}", raised_exception: true)
      end

      # DataLoader.get_text_file_contents decrypts a vault-armored source
      # (_decrypt_if_vault_data) before decoding it, so reading the raw file
      # copied the $ANSIBLE_VAULT armor to dest instead of the plaintext. A
      # decryption failure is an uncaught task crash whose caused-by Origin
      # is the template file (live-verified against 2.21.6).
      raw_content = String.new(template_bytes)
      if raw_content.starts_with?("$ANSIBLE_VAULT;") && Krikri::Vault.encrypted?(raw_content)
        begin
          template_bytes = Krikri::Vault.maybe_decrypt(raw_content).to_slice
        rescue ex : Krikri::Vault::Error
          return ActionResult.crash_failure(Krikri::Vault.decrypt_failure_message(ex), origin: src)
        end
      end

      # A source that is not valid UTF-8 is not a failure in real: its
      # DataLoader.get_text_file_contents decodes strictly, and on a
      # UnicodeDecodeError re-decodes with errors="surrogateescape",
      # deprecating the file ("could not be decoded as 'utf-8'. Invalid
      # content has been escaped.") and keeping the undecodable bytes as
      # escapable characters for the rest of the action (live-verified vs
      # 2.21.6, issue #1531: a binary.bin template lands at dest
      # byte-identical). The write side restores those bytes - see
      # plugins/template.cr's _template_surrogate_escape handling.
      strict_content = String.new(template_bytes)
      surrogate_escaped = !strict_content.valid_encoding?
      template_content = strict_content
      if surrogate_escaped
        Krikri::ResultDisplay.emit_core_deprecation(
          "File '#{src}' could not be decoded as 'utf-8'. Invalid content has been escaped. " \
          "This feature will be removed from ansible-core version 2.23. This file must be UTF-8 encoded."
        )
        template_content = Krikri::SurrogateEscape.decode(template_bytes)
      end

      # Both branches carry user file bytes into the plugin param wire, where
      # BasePlugin's one unescape pass restores marker-namespace characters.
      # Escaping here (source and verbatim alike) and leaving the tokens in
      # place keeps that single pass exact; unescaping the rendered output
      # here would turn a variable value's own sentinel bytes into control
      # characters.
      template_content = Krikri.escape_user_markers(template_content)

      # Real merges the task-param override set through Templar.from_kwargs
      # before is_possibly_template or any header parse, so equal start
      # strings crash the task with the bare ValueError even for plain
      # content and even when a `#jinja2:` header would override one of
      # them.
      if detail = PluginHelpers::TemplateDirectives.distinct_start_strings_error(
           delimiter_param("block_start_string", "{%"),
           delimiter_param("variable_start_string", "{{"),
           delimiter_param("comment_start_string", "{#"))
        return ActionResult.crash_failure(detail)
      end

      # Render template on CONTROLLER. A source with no delimiter marker at
      # all is never compiled by real: its templating engine's
      # is_possibly_template gate hands the string back object-for-object,
      # so no Jinja behavior reaches it - Jinja's own CRLF-to-LF lexer
      # normalization and the trailing-newline convention included. A role
      # that vendors stock message-of-the-day scripts (arillso.motd's
      # 90-updates-available and friends are CRLF with no `{{`/`{%`) then
      # keeps those CRLF bytes: real wrote them verbatim, so its converged
      # host compares EQUAL on the check re-run, while a rendered-and-
      # normalized LF copy read `changed` (issue #2353). Verbatim content is
      # also what makes a non-UTF-8 source land byte-identical.
      would_render = template_engine_would_render?(template_content)
      effective_newline_sequence = PluginHelpers::TemplateDirectives.peek_newline_sequence(template_content) || newline_sequence
      protect_newlines = would_render && effective_newline_sequence != "\n"
      rendered_content = if would_render
                           render_template(template_content, src, protect_newlines, effective_newline_sequence, metadata_src, metadata_dest)
                         else
                           template_content
                         end
      unless rendered_content
        # Every shape a failed render takes - which crash wording, which
        # Origin its caused-by stanza points at, whether the executor must
        # look up the failing value's own definition - is decided in one
        # place (see Krikri::TemplateRenderFailure). This plugin only hands
        # over what its own rescues observed.
        return TemplateRenderFailure.result(TemplateRenderFailure::Observation.new(
          template_path: src,
          message: @render_error,
          undefined: @render_error_undefined,
          type_error: @render_error_type_error,
          type_error_origin: @render_error_type_origin,
          plugin_failure: @render_error_plugin_failure,
          plugin_cause: @render_error_plugin_cause,
          plugin_cause_origin: @render_error_plugin_cause_origin,
          plugin_cause_help: @render_error_plugin_cause_help,
          storage: @render_error_storage,
          directive_error: @directive_error,
          unknown_filter: @render_error_unknown_filter,
          unknown_filter_line: @render_error_unknown_filter_line,
          unknown_var_filter: @render_error_unknown_var_filter,
          lookup: @render_error_lookup,
          template_syntax: @render_error_template_syntax,
          template_syntax_line: @render_error_template_syntax_line,
          template_missing: @render_error_template_missing,
        ))
      end

      # newline_sequence: Ansible passes this to the Jinja2 environment, where
      # only the lexer's TOKEN_DATA (template source text) and string literal
      # newlines are normalized - newlines inside a substituted variable's
      # value keep their original bytes (issue #3738). The engine's lexer
      # normalizes source newlines to "\n", so the finished render takes the
      # split/rejoin pass over its remaining newlines, while output values had
      # their line endings protected with NEWLINE_MARK for the pass and are
      # restored afterwards. Done AFTER render_template's trailing-newline
      # normalization so the appended final newline obeys the sequence too.
      #
      # Only for content Ansible's templating engine would actually
      # compile: a string holding no template syntax is handed back
      # byte-for-byte (its is_possibly_template gate bypasses the Jinja
      # lexer, and with it this normalization) - live-verified against
      # 2.21.6, where newline_sequence: "\r" on a plain `A\nB\n` source
      # still writes LF bytes while the same body with one `{{ }}` added
      # comes out fully CR-converted (kpg issue #1072: the difference
      # surfaced in a failed copy deployment's reported source checksum).
      if protect_newlines
        rendered_content = rendered_content.split(/\r\n|\r|\n/).join(effective_newline_sequence)
        rendered_content = restore_output_newlines(rendered_content)
      end

      # output_encoding: Ansible's action plugin writes the rendered result
      # into its own temporary file with Python's
      # `to_bytes(resultant, encoding=output_encoding, errors=...)` and only
      # THEN hands the task to the copy action plugin - so a non-string
      # output_encoding crashes the ACTION plugin with Python's own
      # TypeError, before the copy module's spec ever sees the args. That
      # makes the crash the first thing such a task reports: a typo'd
      # option or a wrong-typed bool beside the literal is never
      # reported (live-verified vs 2.19.11: int/float/bool/list/dict all
      # crash here, and so do the typo'd and the wrong-typed-boolean
      # neighbours). Placed after the render for the same reason real
      # encodes after it - a broken template body still reports the
      # template error first.
      output_encoding, encode_crash = template_output_encoding
      if encode_crash
        return ActionResult.crash_failure(encode_crash)
      end
      if output_encoding
        unless known_output_encoding?(output_encoding)
          return ActionResult.crash_failure("unknown encoding: #{output_encoding}")
        end
        # Real encodes the rendered text right here, so a valid codec that
        # cannot represent a character fails the action plugin with Python's
        # UnicodeEncodeError wording (surrogate_or_strict), before copy runs.
        if PythonCodecs.known?(output_encoding)
          _, encode_error = PluginHelpers::TextFileIO.encode(rendered_content, output_encoding)
          return ActionResult.crash_failure(encode_error) if encode_error
        end
      end

      # Real delegates the rendered task to copy's action plugin, whose _run
      # rejects the internal parameters with a raised AnsibleActionFail
      # before its required/mutex checks.
      if internal = Krikri.copy_internal_param_name(@params)
        return ActionResult.action_failure(%(Invalid parameter specified: "#{internal}"))
      end

      # An empty dest passes template.py's own None check, then the source
      # is found and rendered; the copy action it delegates to rejects it
      # with its truthiness check only afterwards (copy.py:428-444), so a
      # missing or broken template still reports its own error first.
      return template_copy_action_failure("dest is required") if @params["dest"]? == ""

      if conflict = template_src_content_conflict
        return conflict
      end

      # Modify params to send rendered CONTENT to remote instead of template path
      # The remote plugin will receive the rendered content, not the template
      modified_params = @params.dup
      modified_params.delete("src")                 # Remove src parameter
      modified_params["content"] = rendered_content # Add rendered content
      # Ansible's template action writes the rendered result into a temp
      # file under the controller's local tmp
      # (~/.ansible/tmp/ansible-local-<pid><rand>/tmp<rand>/<src basename>,
      # two tempfile.mkdtemp calls), and the copy action's _get_diff_data
      # reports THAT path as the template task's diff after-header - the
      # module's src, not the resolved role template path (live-verified
      # vs 2.19.11; krikri-role-tester's Compare masks the random parts).
      # krikri hands the rendered content to the module directly, so the
      # same-shaped path is synthesized here; the basename matches the
      # real source, so the dest-is-a-directory basename logic and the
      # module's `src` echo are unaffected.
      staged_src = Path.new(Krikri::LocalTmp.staged_dir) / File.basename(src)
      modified_params["_rendered_from_template"] = staged_src.to_s # Template module src/diff echo
      modified_params["_template_surrogate_escape"] = "1" if surrogate_escaped
      modified_params["output_encoding"] = output_encoding if output_encoding

      ActionResult.success?(modified_params, changed: false)
    end

    # Ansible's template action keeps the user's original args (stripping
    # only template-only options), rewires src to the rendered temp file,
    # and delegates to the copy action plugin, whose required/mutex checks
    # run against those args: a truthy src (always the rendered file here)
    # beside a non-None content: fails "src and content are mutually
    # exclusive". Only an explicitly null content: escapes, which the param
    # wire carries as NONE_SENTINEL.
    private def template_src_content_conflict : ActionResult?
      content = @params["content"]?
      return nil if content.nil? || content == Krikri::NONE_SENTINEL
      template_copy_action_failure("src and content are mutually exclusive")
    end

    # A failed result RETURNED by the delegated copy action (not raised),
    # which real wraps with the "Action failed." middle segment.
    private def template_copy_action_failure(msg : String) : ActionResult
      failed = JSON.parse({"changed" => false, "failed" => true, "msg" => msg}.to_json)
      ActionResult.final(failed)
    end

    # The encoding Ansible's template action plugin writes the rendered
    # result with, and the Python TypeError it dies with when the value
    # cannot be one - the pair `{encoding, crash_message}`, exactly the
    # shape of Ansible's own line
    # `output_encoding = self._task.args.get('output_encoding', 'utf-8') or 'utf-8'`
    # followed by its `to_bytes(resultant, encoding=output_encoding)`
    # (template.py:74 and :158, live-verified against 2.19.11):
    #
    # - a FALSY value is silently the default: `false`, `0`, `0.0`, an
    #   explicit None and an empty list/dict all deploy as utf-8, so the
    #   plugin binary must not be handed the literal's own text (it would
    #   try to encode to "false"/"0" and fail a task real completes);
    # - a TRUTHY non-string value crashes Python's codec stack - "encode()
    #   argument 'encoding' must be str, not _AnsibleTaggedInt" for an
    #   int, plain 'bool' for a bool (bools are not tagged in Ansible 2.19),
    #   '_AnsibleTaggedFloat'/'_AnsibleTaggedList'/'_AnsibleTaggedDict'
    #   for the rest;
    # - a plain string is the codec name as written (an unknown one still
    #   fails the task with Ansible's "unknown encoding: ..." wording, which
    #   the plugin binary produces). A LIST of plain strings is
    #   indistinguishable from such a string on the params wire (the
    #   parser comma-joins it), so it keeps the string reading - the one
    #   deliberate gap here; a list with non-string members keeps its
    #   marker and is read as the list Ansible sees.
    private def template_output_encoding : {String?, String?}
      raw = @params["output_encoding"]?
      return {nil, nil} if raw.nil?
      return {"utf-8", nil} if raw.empty? || raw == Krikri::NONE_SENTINEL
      if members = Krikri.list_param_members(raw)
        return {"utf-8", nil} if members.empty?
        return {nil, "encode() argument 'encoding' must be str, not _AnsibleTaggedList"}
      end
      if native = Krikri.non_string_scalar(raw)
        return {nil, template_encode_crash(native)} if Krikri.python_param_truthy?(raw)
        return {"utf-8", nil}
      end
      if (parsed = (JSON.parse(raw) rescue nil)) && (parsed.as_a? || parsed.as_h?)
        return {"utf-8", nil} if parsed.as_a?.try(&.empty?) || parsed.as_h?.try(&.empty?)
        return {nil, template_encode_crash(parsed)}
      end
      if raw.includes?(Krikri::NON_STRING_MEMBER_PREFIX)
        return {nil, "encode() argument 'encoding' must be str, not _AnsibleTaggedList"}
      end
      {raw, nil}
    end

    private def template_encode_crash(native : JSON::Any) : String
      "encode() argument 'encoding' must be str, not #{Krikri.python_value_type_name(native)}"
    end

    # Whether *name* is a codec Ansible's Python stack can encode to. Real
    # resolves the name in its own codec registry and raises
    # LookupError("unknown encoding: <name>") for one it does not have -
    # from the same to_bytes call as the non-string crash above, so an
    # unknown codec is reported as an action-plugin crash there too, not
    # as a module failure. The candidate search mirrors the plugin
    # binary's own encode_output (Ansible's documented "latin-1" is
    # "latin1"/"ISO-8859-1" to iconv); the byte-level conversion itself
    # still happens in the plugin binary, which is the only place the
    # rendered content exists.
    private def known_output_encoding?(name : String) : Bool
      return true if name.downcase == "utf-8" || name.downcase == "utf8"
      {name, name.delete("-_"), name.upcase, name.delete("-").upcase}.each do |candidate|
        begin
          "".encode(candidate)
          return true
        rescue ArgumentError
        end
      end
      false
    end

    # Render a Jinja2 template with krikri-jinja. A role-local
    # `filter_plugins/*.py` filter is resolved on demand and registered on
    # this render's own engine, then the render is retried once.
    #
    # One value-provenance scope spans the whole render: the eager scope
    # preparation below resolves the variables real would template lazily
    # at their use, and a filter that deprecates its INPUT (from_yaml/
    # from_yaml_all) runs later, during the engine's render - to real both
    # halves are one templating operation, so the values prepared here must
    # still be attributable there.
    private def render_template(template_content : String, template_path : String,
                                protect_newlines : Bool, newline_sequence : String,
                                metadata_src : String, metadata_dest : String?) : String?
      VarSubstitutor.with_prepared_value_scope do
        LookupReplay.scope do |_|
          render_template_body(template_content, template_path, protect_newlines, newline_sequence, metadata_src, metadata_dest)
        end
      end
    end

    private def render_template_body(template_content : String, template_path : String,
                                     protect_newlines : Bool, newline_sequence : String,
                                     metadata_src : String, metadata_dest : String?) : String?
      directive, content = PluginHelpers::TemplateDirectives.parse(template_content)
      option_texts = {
        "block_start_string"    => delimiter_param("block_start_string", "{%"),
        "block_end_string"      => delimiter_param("block_end_string", "%}"),
        "variable_start_string" => delimiter_param("variable_start_string", "{{"),
        "variable_end_string"   => delimiter_param("variable_end_string", "}}"),
        "comment_start_string"  => delimiter_param("comment_start_string", "{#"),
        "comment_end_string"    => delimiter_param("comment_end_string", "#}"),
        "trim_blocks"           => jinja_bool_param(@trim_blocks_param, default: true).to_s,
        "lstrip_blocks"         => jinja_bool_param(@lstrip_blocks_param, default: false).to_s,
      }
      options = PluginHelpers::TemplateDirectives.lexer_options(option_texts, directive)
      content, options = remap_empty_start_delimiters(content, options)
      content = PluginHelpers::TemplateDirectives.apply_line_prefixes(content, directive, options)
      content = rewrite_jinja_compat(content) unless custom_delimiters?(options)
      content = TemplateNewlineMarkEscape.escape_literal_text(content, options) if protect_newlines
      content = mark_literal_newlines(content, options) if protect_newlines
      @render_lexer_options = options

      # Same deferred filter_plugins trigger as the bridge entries (see
      # PythonFilterRunner#scan_for_filter_use): a template-module .j2
      # whose content uses a filter is exactly where real Ansible loads
      # every filter_plugins file of the loaded roles + the
      # playbook-adjacent dir and warns about an unloadable one - a
      # static or filter-free template stays silent (issue #307,
      # live-verified vs 2.19.11). This engine derives its own
      # environment, so the parse-level gate has to run here.
      parsed_template : KrikriJinja::Nodes::TemplateNode? = nil
      begin
        template = KrikriJinja::Parser.parse(content, options)
        normalize_literal_newlines(template, newline_sequence) if protect_newlines
        parsed_template = template
        Krikri::PythonFilterRunner.scan_for_filter_use(template, @vars["playbook_dir"]?.try(&.as_s?))
      rescue ex : KrikriJinja::TemplateError
        # Real compiles the file before any of it runs, so a syntax error
        # fails the task right here - before a variable's own value is
        # templated - taking the crash shape (see
        # @render_error_template_syntax). Any other parse failure is left to
        # the render below, which re-raises it for the generic wording.
        if ex.kind.syntax?
          @render_error_template_syntax = TemplateSyntaxErrorText.wrap(ex.raw_message)
          @render_error_template_syntax_line = ex.line
          return nil
        end
        nil
      end

      search_stack = extend_ansible_search_path(template_path)
      template_scope = prepare_template_vars_json(template_path, parsed_template, metadata_src, metadata_dest)
      template_vars = template_scope.vars

      # The read deprecations this file's AST names trip are emitted once
      # the render outcome is known (see
      # #emit_template_deprecation_probes); the gate that emission walks
      # needs this render's own engine and scope up front (see
      # #prepare_frame_gate).
      template_loader = build_template_loader(search_stack, protect_newlines ? options : nil)
      @template_loader = template_loader
      engine = KrikriJinja.derive_engine(
        template_loader, options,
        KrikriJinja.ansible_strict_undefined,
        JinjaHostContext.new(template_vars, template_scope.whole_scope_source)
      )
      if template = parsed_template
        prepare_frame_gate(engine, template_vars, template)
      end
      @template_render_attempted = false
      @template_render_compile_checked = false
      @render_lookup_mark = nil
      begin
        # Ansible/Jinja2 compile the WHOLE template before any of it runs,
        # so every filter name in a non-soft frame is resolved at compile
        # time: an unknown filter fails the task even from a branch that
        # never executes when the nearest enclosing construct is a for,
        # with, filter/set/call block or the top level (an `{% if %}` over
        # an empty list wrapping a `{% for %}`; issue #651, live-verified
        # vs 2.19.11). An if branch or conditional expression is a SOFT
        # frame - real defers the name there and only fails at render time
        # if it is actually evaluated (issue #660). The engine itself only
        # raises when a filter node is evaluated, so the same "unknown
        # filter" error is raised up front here for the non-soft names and
        # the rescue below handles it through its normal path - including
        # the role-local filter_plugins retry, which registers the filter
        # on this engine before re-rendering.
        if template = parsed_template
          validate_template_filters(engine, template)
        end
        @template_render_compile_checked = true
        @template_render_attempted = true
        @render_lookup_mark = LookupReplay.mark
        rendered = render_once(engine, content, template_scope, parsed_template, protect_newlines)
      rescue ex : KrikriJinja::TemplateError
        # A role-local `filter_plugins/*.py` / `test_plugins/*.py` plugin
        # is resolved on demand and registered on this render's own engine,
        # then the render retried; UnknownFilter.retry_render loops because
        # a template may name several such filters (or a role-local one
        # beside a genuinely unknown one).
        outcome = UnknownFilter.retry_render(
          ex,
          ->(name : String) { UnknownFilter.ensure_python_filter(name, template_vars, engine, template_scope.whole_scope_source) },
          ->(name : String) { KrikriJinjaFilters.ensure_python_test(name, template_vars, engine, template_scope.whole_scope_source) }
        ) do
          @render_lookup_mark = LookupReplay.mark
          render_once(engine, content, template_scope, parsed_template, protect_newlines)
        end
        if outcome.success?
          rendered = outcome.unwrap_value
        else
          remaining = outcome.unwrap_error
          if filter_name = UnknownFilter.unknown_name(remaining)
            # Still unknown after the role-local plugin chance: real fails
            # at compile time with the uncaught TemplateAssertionError
            # shape (see @render_error_unknown_filter) when the name sat in
            # a non-soft frame, but a soft-frame name (if branch,
            # conditional expression) that reached evaluation is real's
            # RENDER-time failure wording instead (live-verified vs
            # 2.19.11, issue #660) - it only ever errors once evaluated, so
            # a false if keeps the task passing. @template_render_compile_checked is
            # set before the first render, so it is false only for an error
            # raised by validate_template_filters above.
            @render_error_unknown_filter = UnknownFilter.wording(filter_name, !@template_render_compile_checked)
          end
          # An unknown TEST is the same compile failure.
          if remaining.kind.syntax? && UnknownFilter.unknown_name(remaining, "test")
            @render_error_unknown_filter = TemplateSyntaxErrorText.wrap(remaining.raw_message)
            @render_error_unknown_filter_line = remaining.line
          end
          raise remaining
        end
      end
      # The render completed (first attempt or after a filter/test retry):
      # every frame whose code ran is covered by the full AST walk.
      emit_template_deprecation_probes(parsed_template, template_vars, template_path, failed: false)
      rendered
    rescue ex : PluginHelpers::TemplateDirectives::Error
      # The template's own `#jinja2:` directive line failed validation
      # (see PluginHelpers::TemplateDirectives.parse) - carried separately
      # from @render_error so execute can give it the crash shape (fatal
      # "Task failed: ..." wrapper, template-file Origin) instead of the
      # generic "Failed to render template: ..." wording.
      @directive_error = TemplateSyntaxErrorText.wrap(ex.message || "")
      nil
    rescue ex : VariableSubstitutor::FilterEngine::UnknownFilterError
      # The VAR pre-render (prepare_template_vars_json) raises this unwrapped
      # from JinjaRenderer when a variable's own value uses an unknown filter:
      # real 2.19.11 compiles the value when the template reads it and fails
      # as the uncaught "Syntax error in template: No filter named 'x'."
      # crash (issue #709), not the generic "Failed to render template"
      # wording. A FilterFailureError (the filter WAS found, its own body
      # failed) keeps the generic wording - real never calls it an unknown
      # filter it just successfully ran.
      if (msg = ex.message) && UnknownFilter.detail?(msg)
        @render_error = TemplateSyntaxErrorText.wrap(msg)
        @render_error_unknown_var_filter = true
      else
        @render_error = ex.message
      end
      nil
    rescue ex : KrikriJinja::TemplateError
      # A filter/test argument-validation TypeError (FT-003/005/006/018/028):
      # ansible wraps it as the plugin's own failure and lets it unwind as
      # the template crash shape, with the wrapper as the caused-by stanza.
      if wrapped = Krikri::EnginePluginArgumentError.from_template_error(ex, content || template_content)
        detail = wrapped.message || ""
        @render_error_plugin_failure, @render_error_plugin_cause = PluginFailure.split_chain(detail)
        @render_error = detail
        emit_template_deprecation_probes(parsed_template, template_vars, template_path, failed: true) if @template_render_attempted
        return nil
      end
      # A bound method or function as the template's whole output is
      # ansible's variable-storage refusal, which real chains one level
      # deeper than the other crash shapes (see @render_error_storage).
      if ex.is_a?(Krikri::VariableStorageError)
        @render_error = "Error rendering template: #{ex.raw_message}"
        @render_error_storage = {ex.type_name, ex.repr}
        emit_template_deprecation_probes(parsed_template, template_vars, template_path, failed: true) if @template_render_attempted
        return nil
      end
      @render_error_type_error = Krikri.template_type_error_wording(ex)
      if ex.kind == KrikriJinja::ErrorKind::Type && (text = content) && (vars = template_vars)
        stripped = text.strip
        if VarSubstitutor.single_top_level_span?(stripped)
          inner = VarSubstitutor.whole_span_expression(stripped)
          if wording = VariableSubstitutor::JinjaRenderer.membership_expression_error_wording(inner, vars, decode: false, lookup_mark: @render_lookup_mark)
            @render_error_type_error = "Error rendering template: #{wording}"
          end
        end
      end
      # A test plugin, or a filter plugin, that raised inside the render
      # arrives wrapped like a lookup plugin's failure does: recover the
      # plugin's own wording from the engine's "line N: " wrapper, then
      # split it into the stanza real prints and the cause record its
      # Display chains behind it. A filter's wrapper is already the whole
      # stanza ("The filter plugin 'x' failed: <cause>").
      if detail = TestPluginError.executed_detail(ex.raw_message)
        if ex.is_a?(Krikri::TestPluginTemplateError)
          @render_error_plugin_failure = detail.sub(/ failed: .*\z/m, " failed.")
          @render_error_plugin_cause = ex.cause_text
          @render_error_plugin_cause_origin = ex.cause_origin
          @render_error_plugin_cause_help = ex.cause_help
        else
          @render_error_plugin_failure, @render_error_plugin_cause = PluginFailure.split_chain(detail)
        end
      elsif detail = PluginFailure.executed_filter_detail(ex.raw_message)
        if ex.is_a?(Krikri::FilterPluginTemplateError)
          @render_error_plugin_failure = detail.sub(/ failed: .*\z/m, " failed.")
          @render_error_plugin_cause = ex.cause_text
          @render_error_plugin_cause_origin = ex.cause_origin
          @render_error_plugin_cause_help = ex.cause_help
        else
          @render_error_plugin_failure, @render_error_plugin_cause = PluginFailure.split_chain(detail)
        end
      end
      @render_error_undefined = ex.kind == KrikriJinja::ErrorKind::Undefined
      # An include/import/extends whose name no search-path entry holds:
      # real's Jinja loader raises TemplateNotFound carrying the path list,
      # and the action plugin lets it unwind - the block's cause is that
      # wording at the TEMPLATE file's Origin, not the engine's own "line
      # N: template "x" not found" (live-verified vs 2.21.6).
      if ex.kind == KrikriJinja::ErrorKind::Loader
        if (missing = ex.template_name) && (loader = @template_loader)
          @render_error_template_missing = template_missing_wording(missing, loader.paths)
        end
      end
      @render_error = ansible_wording(ex, line_prefix: !@render_error_undefined)
      # An unhandled engine TemplateError (e.g. a macro called without a
      # required parameter: "parameter 'b' was not provided") is a real
      # Jinja render failure that Ansible's template action lets unwind as
      # the bare message with the TEMPLATE file as its Origin, not krikri's
      # generic "Failed to render template: line N: ..." fallback. Keep
      # shapes with a dedicated crash result above untouched, and keep
      # recursion errors on their existing path (another branch handles
      # them).
      unless ex.is_a?(KrikriJinja::TemplateRecursionError) ||
             ex.is_a?(Krikri::VariableStorageError) ||
             ex.kind == KrikriJinja::ErrorKind::Loader ||
             @render_error_undefined ||
             @render_error_type_error ||
             @render_error_plugin_failure ||
             @render_error_template_missing ||
             @render_error_unknown_filter ||
             @render_error_unknown_var_filter ||
             @render_error_template_syntax
        # A syntax error here is in a file the template pulled in, and a
        # "... found." one is a name Jinja only looks up while rendering:
        # real words both as template errors.
        @render_error_type_error = if ex.kind.syntax?
                                     TemplateSyntaxErrorText.wrap(ex.raw_message)
                                   elsif ex.raw_message.matches?(/\ANo (filter|test) named '[^']*' found\.\z/)
                                     "Error rendering template: #{ex.raw_message}"
                                   elsif ex.raw_message.matches?(/\A(?:not enough|too many) values to unpack \(expected \d+(?:, got \d+)?\)\z/)
                                     # A for-loop target unpack failure (issue #3612) is
                                     # real's render-failure wrapper, like the TypeError
                                     # shapes above, not a bare engine message.
                                     "Error rendering template: #{ex.raw_message}"
                                   else
                                     ex.raw_message
                                   end
      end
      # A failed render still trips what the top-level frame's prologue
      # resolved before the failure (see #emit_template_deprecation_probes).
      emit_template_deprecation_probes(parsed_template, template_vars, template_path, failed: true) if @template_render_attempted
      nil
    rescue ex : Krikri::PythonLookupRunner::LookupError
      # A value the template read names a lookup plugin this host does
      # not have: real's own exception escapes the action plugin (see
      # @render_error_lookup), so it keeps the crash shape rather than
      # the generic wording.
      @render_error = ex.message
      @render_error_lookup = ex.message
      emit_template_deprecation_probes(parsed_template, template_vars, template_path, failed: true) if @template_render_attempted
      nil
    rescue ex : Krikri::TemplateRenderUndefinedError
      # A lookup('template') file that failed to render - an undefined
      # variable, or an unhandled engine TemplateError such as a macro
      # missing a required parameter (WS-032) - unwinds out of the action
      # plugin the way real's own render failure does: crash shape with
      # the looked-up template FILE as the caused-by Origin.
      @render_error = ex.message
      @render_error_type_error = ex.message
      @render_error_type_origin = File.expand_path(ex.template_path)
      emit_template_deprecation_probes(parsed_template, template_vars, template_path, failed: true) if @template_render_attempted
      nil
    rescue ex
      @render_error = ex.message
      emit_template_deprecation_probes(parsed_template, template_vars, template_path, failed: true) if @template_render_attempted
      nil
    end

    # Renders through the engine once, reporting how many `{{ }}` output
    # values the render produced (and the last finalized one, which only a
    # single-output result's caller uses). Ansible's Jinja concat yields None -
    # never "" - for a body that emitted nothing, and that None only becomes
    # "" after the trailing-newline top-up #render_once applies (see there).
    private def render_tracking_output(engine : KrikriJinja::Engine, content : String,
                                       template_scope : TemplateRenderScope,
                                       template : KrikriJinja::Nodes::TemplateNode?,
                                       protect_newlines : Bool) : {String, Int32, KrikriJinja::AnyValue?, Bool}
      hook_calls = 0
      native_value : KrikriJinja::AnyValue? = nil
      native_none = false
      previous_finalize = engine.finalize
      engine.finalize = ->(value : KrikriJinja::AnyValue) do
        hook_calls += 1
        # A mapping's iteration yields its marked keys as VALUES; real
        # writes the Python scalar into the file (issue #2824).
        value = VariableSubstitutor::JinjaRenderer.decode_marked_value(value)
        # The None->"" mapping in the shared ansible_finalize belongs to
        # Ansible's template ACTION (it does `if resultant is None:
        # resultant = ''`), not to real's own _ansible_finalize, which only
        # lazifies containers. A single-output body therefore has to see the
        # unfinalized None here to reproduce that action-side collapse.
        native_none = value.raw.nil?
        finalized = previous_finalize ? previous_finalize.call(value) : value
        finalized = protect_output_newlines(finalized) if protect_newlines
        native_value = finalized
        finalized
      end
      output_count, rendered = begin
        scope = template_scope.engine_vars.transform_values { |value| engine_scope_value(value) }
        # The engine scope leaves out the names this file can only reach by
        # string; the resolver prepares one at its read, the way real
        # templates a variable where a template uses it (issue #2945).
        result = if node = template
                   engine.render_parsed_result(node, scope, resolver: template_scope.resolver)
                 else
                   engine.render_result(content, scope)
                 end
        # What reached the file itself: nodes captured by a macro, call, set
        # or filter block are not items of the template's own output.
        count = result.result_nodes.to_i32
        if hook_calls != count
          native_value = result.value
          native_none = false
        end
        # A marker embedded in the rendered TEXT (`d | list | join`, a
        # `{% for %}` body concatenating keys) never reached an output node
        # as a value, so decode it here (issue #2824).
        {count, VariableSubstitutor::JinjaRenderer.decode_marked_text(result.text)}
      ensure
        engine.finalize = previous_finalize
      end
      {rendered, output_count, native_value, native_none}
    end

    # Renders through the engine once and applies Ansible's own
    # trailing-newline convention to the result.
    private def render_once(engine : KrikriJinja::Engine, content : String,
                            template_scope : TemplateRenderScope,
                            template : KrikriJinja::Nodes::TemplateNode?,
                            protect_newlines : Bool) : String
      template_vars = template_scope.vars
      rendered, output_count, native_value, native_none = render_tracking_output(engine, content, template_scope, template, protect_newlines)
      # Ansible's Jinja concat returns the native value (a bool, list, dict,
      # None, ...) when the render emitted exactly ONE item - `{{ true }}\n`
      # qualifies because Jinja's lexer chomps the trailing newline, and so do
      # `{% set %}...{{ true }}` and an `{% if %}` wrapping one value, since
      # Jinja counts emitted values rather than template nodes. Any output
      # TEXT beside it makes the concat join and stringify instead, which the
      # comparison against the value's own Python str detects (an extra text
      # node can only make the render longer than that str).
      #
      # _post_render_mutation restores trailing newlines ONLY for a str
      # result and the template action writes str(value), so `{{ true }}\n`
      # writes "True" with no newline, `{{ [1, 2] }}\n` writes "[1, 2]"
      # (6 bytes), `{{ none }}\n` writes an empty file, and a string body
      # still takes the top-up below (issue #2774).
      if output_count == 1
        return "" if native_none && rendered.empty?
        # Markup is a Python str subclass, so real's concat sees a str result
        # and restores the newline for it just like a plain string.
        if value = native_value
          # A single-output template whose value is a Python bound method or
          # function never reaches the file: ansible's variable-storage
          # conversion refuses it (issues #2806 and #2815, live-verified vs
          # 2.21.6).
          Krikri.refuse_unstorable(value)
        end
        if (value = native_value) && !value.raw.is_a?(String) && !value.raw.is_a?(KrikriJinja::Markup)
          native = VariableSubstitutor::JinjaRenderer.elide_omitted(KrikriJinja.to_json_any(value))
          python_text = VariableSubstitutor::VariableLookup.new(template_vars).format_value_output(native)
          return python_text if rendered == python_text
        end
      end
      # Ansible drops an `omit` value out of a rendered string entirely -
      # a template whose body is `A{{ omit }}B` writes "AB" (live-verified
      # against 2.19.11), the same drop its finalize pass applies inside
      # dict/list values. Without this the sentinel string every other path
      # compares against would leak into the written file verbatim.
      rendered = rendered.gsub(Krikri::OMIT_SENTINEL, "") if rendered.includes?(Krikri::OMIT_SENTINEL)
      # Ansible's own _post_render_mutation doesn't just append one \n:
      # it counts the trailing newlines of the template SOURCE against
      # those of the rendered result and appends the difference, so a
      # source ending in two newlines stays two after Jinja chomps one
      # and trim_blocks eats block-tag ones (live-verified: a source
      # ending "{% endfor %}\n\n" writes both newlines after the loop).
      # It only does that for a STRING result, so the top-up depends on
      # whether anything was emitted, not on whether the text is empty:
      # `{{ empty }}\n` writes "\n" (one `{{ }}` node printed "") while
      # `{% if false %}{{ empty }}{% endif %}\n` writes a 0-byte file
      # (no node emitted - the None -> "" collapse happens afterwards);
      # both live-verified vs 2.21.6, and nullmailer's adminaddr.j2 is
      # the first shape (issue #2235).
      rendered_trailing = if protect_newlines
                            protected_trailing_newline_count(rendered)
                          else
                            trailing_newline_count(rendered)
                          end
      if (!rendered.empty? || output_count > 0) && (missing = trailing_newline_count(content) - rendered_trailing) > 0
        rendered += "\n" * missing
      end
      rendered
    end

    private def trailing_newline_count(string : String) : Int32
      string.size - string.rstrip('\n').size
    end

    private def protected_trailing_newline_count(string : String) : Int32
      chars = string.chars
      count = 0
      i = chars.size - 1
      while i >= 0
        if chars[i] == '\n'
          count += 1
          i -= 1
        elsif chars[i] == 'N' && i > 0 && chars[i - 1] == NEWLINE_MARK
          count += 1
          i -= 2
        else
          break
        end
      end
      count
    end

    private def protect_output_newlines(value : KrikriJinja::AnyValue) : KrikriJinja::AnyValue
      case raw = value.raw
      when String
        KrikriJinja::AnyValue.new(encode_protected_newlines(raw))
      when KrikriJinja::Markup
        KrikriJinja::AnyValue.new(KrikriJinja::Markup.new(encode_protected_newlines(raw.value)))
      else
        value
      end
    end

    private def encode_protected_newlines(text : String) : String
      return text unless text.includes?('\n') || text.includes?('\r') || text.includes?(NEWLINE_MARK)
      String.build(text.bytesize) do |io|
        text.each_char do |char|
          if char == '\r'
            io << NEWLINE_MARK << 'R'
          elsif char == '\n'
            io << NEWLINE_MARK << 'N'
          elsif char == NEWLINE_MARK
            io << NEWLINE_MARK << 'E'
          else
            io << char
          end
        end
      end
    end

    private def restore_output_newlines(text : String) : String
      return text unless text.includes?(NEWLINE_MARK)
      chars = text.chars
      String.build(text.bytesize) do |io|
        i = 0
        while i < chars.size
          if chars[i] == NEWLINE_MARK && i + 1 < chars.size
            case chars[i + 1]
            when 'N'
              io << '\n'
              i += 2
              next
            when 'R'
              io << '\r'
              i += 2
              next
            when 'E'
              io << NEWLINE_MARK
              i += 2
              next
            end
          end
          io << chars[i]
          i += 1
        end
      end
    end

    # Compile-time filter-name validation over the whole parsed template,
    # raising the engine's own "unknown filter" wording (the same message
    # shape its runtime evaluation raises) for the first name the render's
    # engine could not resolve AND that Jinja2's compiler would resolve
    # eagerly: a filter whose nearest enclosing construct is an if or a
    # conditional expression sits in a soft frame and is only resolved
    # when actually evaluated (see
    # PythonFilterRunner.collect_compile_time_filter_calls, issue #660).
    # The check MUST mirror the runtime lookup
    # exactly or valid templates break: Context#filter resolves an exact
    # name first, then - for a 2+-dot collection-qualified name - its
    # trailing segment (`ansible.builtin.ternary` -> `ternary`); engine.
    # known_filter? downcases the name and lacks the segment fallback, so
    # neither side of the runtime lookup is available off the shelf and the
    # check consults the render engine's own filter hash directly.
    private def validate_template_filters(engine : KrikriJinja::Engine,
                                          template : KrikriJinja::Nodes::TemplateNode) : Nil
      Krikri::PythonFilterRunner.collect_compile_time_filter_calls(template).each do |(name, line)|
        next if resolvable_filter?(engine, name)
        @render_error_unknown_filter_line = line
        raise KrikriJinja.unknown_name_error("filter", name, line)
      end
    end

    private def resolvable_filter?(engine : KrikriJinja::Engine, name : String) : Bool
      return true if engine.filters.has_key?(name)
      short = name.count('.') >= 2 ? name.rpartition('.')[2] : nil
      !!(short && engine.filters.has_key?(short))
    end

    # The Origin block of *name*'s own stored value when that value is
    # unrendered template text naming a gathered fact's top-level alias -
    # the warning a template file's READ of *name* draws, attributed to the
    # value's defining site rather than to the file (see the caller; issue
    # #961). A value that forwards through another value attributes to the
    # innermost value naming the fact, the same chain rule the `vars`-dict
    # probe follows.
    #
    # A container value points at the leaf real renders FIRST that reads a
    # fact: the leaf's own declaration when its stored template names the
    # fact (real tags every stored value, nested scalars included - issue
    # #1030, Turgon37.bind's `bind__zones_entry_default` whose
    # `SOA.data.serial` leaf is the `{{ ansible_date_time.year~... }}` real
    # Origin'd at defaults/main.yml:219:15), otherwise the innermost value
    # that leaf only FORWARDS to. A templating operation keeps a fact's
    # FIRST access (see #current_fact_deprecation_op) and a container's
    # leaves render in declaration order, so the earliest fact-reading leaf
    # wins (issue #1354: totaldebug.motd's motd_info list names five facts
    # and real pins its one block at the first).
    #
    # The scope's eager pre-render is silent (see
    # #prepare_template_vars_json), so this probe is the only thing left to
    # print a fact read a template reaches this way - including through a
    # chain of containers whose leaves each only forward (issue #2005:
    # ajsalminen.hosts' hosts.j2 loops a role default that forwards to
    # `hosts_default_hosts`, whose own leaf forwards to
    # `hosts_default_ipv4_hosts`, whose address leaf is the fact read real
    # Origin'd at defaults/main.yml:10:12).
    #
    # nil otherwise: no such value, a value with no template in it (nothing
    # re-renders, so no fact is read), several chain candidates that
    # disagree, or a defining site the executor cannot place. *access* is
    # the subscript path the template applied to the name (see
    # #record_read_path): a container read reaches only that subtree, so
    # the leaf it names - not a fact-naming sibling - is the Origin
    # (issue #1354).
    private def re_rendered_var_fact_origin(name : String, seen : Set(String) = Set(String).new, access : Array(String)? = nil) : String?
      return nil unless seen.add?(name)
      value = @vars[name]? || return nil
      host_name = @vars["inventory_hostname"]?.try(&.as_s?)
      case value.raw
      when String
        container_fact_origin(value, name, host_name, [] of String, seen)
      when Hash, Array
        base = VarSubstitutor.access_subtree(value, access) || return nil
        container_fact_origin(base, name, host_name, access || [] of String, seen)
      end
    end

    # The first fact read at or below *base* - the subtree *access* reaches
    # from *name*'s whole value, whose *prefix* is the path real reports the
    # read's declaration at (see #re_rendered_var_fact_origin). Each sibling
    # starts from the ancestors' chain only: a leaf's own hops are not a
    # cycle for the next one, which would otherwise lose that value and
    # attribute the block to a later leaf that shares it (issue #2193).
    private def container_fact_origin(base : JSON::Any, name : String, host_name : String?,
                                      prefix : Array(String), seen : Set(String)) : String?
      case raw = base.raw
      when Array
        raw.each_with_index do |item, index|
          origin = container_fact_origin(item, name, host_name, prefix + [index.to_s], seen.dup)
          return origin if origin
        end
        nil
      when Hash
        raw.each do |key, item|
          origin = container_fact_origin(item, name, host_name, prefix + [key], seen.dup)
          return origin if origin
        end
        nil
      when String
        return nil unless raw.includes?("{{") || raw.includes?("{%")
        # An unconditional read renders before any arm does, so a fact it
        # reaches is the operation's FIRST access even when an arm of the
        # same text names a fact itself (see #unconditional_fact_origin).
        if origin = unconditional_fact_origin(raw, name, host_name, prefix, seen)
          return origin
        end
        return VarSubstitutor.published_var_origin(host_name, name, prefix) if names_top_level_fact?(raw)
        forwarded_fact_origin(raw, seen)
      end
    end

    # The Origin of the first fact access *text* makes BEFORE any of its
    # conditional arms runs: a read of a fact's injected spelling warns at
    # this value's own declaration, and a read of a value that itself reads
    # a fact warns at the innermost value naming it. Reads are taken in the
    # order the render makes them, so the first hit is the block real
    # keeps: galaxyproject.postfix's
    # `"{{ 'smartos' if __postfix_smartos else ansible_os_family | lower }}"`
    # reads the TEST value first, whose own template names the fact, so real
    # Origin'd the read at that value's declaration and printed nothing more
    # when a template file rendered the default a second time - the arm's
    # own fact name is the same operation's later access (issue #2368).
    private def unconditional_fact_origin(text : String, name : String, host_name : String?,
                                          prefix : Array(String), seen : Set(String)) : String?
      names = unconditionally_read_var_names(text) || return nil
      var_reads_for(names, text).each do |(read, access)|
        if VarSubstitutor.top_level_fact_name?(read, @vars)
          return VarSubstitutor.published_var_origin(host_name, name, prefix)
        end
        if origin = re_rendered_var_fact_origin(read, seen.dup, access: access)
          return origin
        end
      end
      nil
    end

    # The distinct Origins the values behind *refs* read a fact at, resolved
    # from the ancestors' chain with each ref on its own branch.
    private def unique_fact_origins(refs : Array(Tuple(String, Array(String)?)), ancestors : Set(String)) : Array(String)
      refs.compact_map { |(ref, access)| re_rendered_var_fact_origin(ref, ancestors.dup, access: access) }.uniq!
    end

    # *names* read from *text*, each paired with the subscript path the text
    # reads it through (nil for a whole-value read). ansible renders a lazy
    # container member only at the access that reaches it, so a chain hop
    # `p_by_persona[sys_key]` must follow only that member - never scanning a
    # fact-naming sibling (issue #3007).
    private def var_reads_for(names : Array(String), text : String) : Array(Tuple(String, Array(String)?))
      accesses = VariableSubstitutor::ExpressionReadPaths.template_read_accesses(text, @vars)
      reads = [] of Tuple(String, Array(String)?)
      names.each do |name|
        if accesses.has_key?(name)
          if paths = accesses[name]
            paths.each { |path| reads << {name, path} }
          else
            reads << {name, nil}
          end
        else
          reads << {name, nil}
        end
      end
      reads
    end

    # The Origin block of the value a leaf's own template text forwards to -
    # a chain hop real renders lazily at the moment the leaf is read, so the
    # warning names the innermost value that reads the fact.
    #
    # Several candidates usually disagree exactly when the text reads
    # different facts down each ARM of a conditional expression, and then
    # the operation's first access is the one its TEST makes: jinja2
    # evaluates `A if C else D` by reading C first and only then the arm it
    # picks (live-verified against 2.21.6: a role value
    # `"{{ run_dir ~ '/x.pid' if debian else omit }}"` inside a dict whose
    # earlier leaves already named `debian`'s fact Origin'd the block at
    # `debian`'s own declaration, never at `run_dir`'s - galaxyproject
    # .slurm's defaults/main.yml, issue #2193). A plain appearance-order
    # scan reads `run_dir` first, and a leaf whose test is fact-free stays
    # nil - never guess at which arm renders.
    private def forwarded_fact_origin(text : String, seen : Set(String)) : String?
      ancestors = seen.dup
      if unconditional = unconditionally_read_var_names(text)
        origins = unique_fact_origins(var_reads_for(unconditional, text), ancestors)
        return origins[0] if origins.size == 1
      end
      origins = unique_fact_origins(var_reads_for(referenced_var_names(text), text), ancestors)
      origins.size == 1 ? origins[0] : nil
    end

    # The variables *text* reads OUTSIDE every conditional arm - the reads
    # a render always makes, in appearance order. nil when the text holds a
    # statement shape this walk does not account for, so the caller keeps
    # the appearance-order answer instead of a partial one.
    private def unconditionally_read_var_names(text : String) : Array(String)?
      return nil unless text.includes?("if")
      template = KrikriJinja::Parser.parse(text, KrikriJinja::LexerOptions.new(trim_blocks: true))
      reads = [] of String
      return nil unless collect_unconditional_reads(template.body, false, reads)
      reads
    rescue KrikriJinja::TemplateError
      nil
    end

    # A read inside a conditional arm may never happen, so it is not
    # collected; a test or an unbraced statement expression always renders.
    private def collect_unconditional_reads(body : Array(KrikriJinja::Nodes::Node), conditional : Bool,
                                            reads : Array(String)) : Bool
      body.each do |node|
        case node
        when KrikriJinja::Nodes::TextNode
          next
        when KrikriJinja::Nodes::OutputNode
          return false unless collect_unconditional_expr_reads(node.expr, conditional, reads)
        when KrikriJinja::Nodes::IfNode
          node.branches.each do |(test, branch)|
            return false unless collect_unconditional_expr_reads(test, conditional, reads)
            return false unless collect_unconditional_reads(branch, true, reads)
          end
          if orelse = node.orelse
            return false unless collect_unconditional_reads(orelse, true, reads)
          end
        when KrikriJinja::Nodes::SetNode
          return false unless collect_unconditional_expr_reads(node.expr, conditional, reads)
          if set_body = node.body
            return false unless collect_unconditional_reads(set_body, true, reads)
          end
        else
          return false
        end
      end
      true
    end

    private def collect_unconditional_expr_reads(expr : KrikriJinja::Nodes::ExprNode, conditional : Bool,
                                                 reads : Array(String)) : Bool
      case expr
      when KrikriJinja::Nodes::ConstNode
        true
      when KrikriJinja::Nodes::NameNode
        reads << expr.name unless conditional
        true
      when KrikriJinja::Nodes::ListExprNode, KrikriJinja::Nodes::TupleExprNode
        expr.items.all? { |item| collect_unconditional_expr_reads(item, conditional, reads) }
      when KrikriJinja::Nodes::DictExprNode
        expr.keys.all? { |key| collect_unconditional_expr_reads(key, conditional, reads) } &&
          expr.values.all? { |value| collect_unconditional_expr_reads(value, conditional, reads) }
      when KrikriJinja::Nodes::BinOpNode
        collect_unconditional_expr_reads(expr.left, conditional, reads) &&
          collect_unconditional_expr_reads(expr.right, conditional, reads)
      when KrikriJinja::Nodes::UnaryOpNode
        collect_unconditional_expr_reads(expr.operand, conditional, reads)
      when KrikriJinja::Nodes::CompareNode
        collect_unconditional_expr_reads(expr.left, conditional, reads) &&
          expr.comparators.all? { |comparator| collect_unconditional_expr_reads(comparator, conditional, reads) }
      when KrikriJinja::Nodes::FilterNode, KrikriJinja::Nodes::TestNode
        collect_unconditional_expr_reads(expr.target, conditional, reads) &&
          expr.args.all? { |arg| collect_unconditional_expr_reads(arg, conditional, reads) } &&
          expr.kwargs.all? { |kwarg| collect_unconditional_expr_reads(kwarg[1], conditional, reads) }
      when KrikriJinja::Nodes::GetattrNode
        collect_unconditional_expr_reads(expr.obj, conditional, reads)
      when KrikriJinja::Nodes::GetitemNode
        collect_unconditional_expr_reads(expr.obj, conditional, reads) &&
          collect_unconditional_expr_reads(expr.key, conditional, reads)
      when KrikriJinja::Nodes::SliceNode
        collect_unconditional_expr_reads(expr.obj, conditional, reads) &&
          [expr.start, expr.stop, expr.step].all? do |part|
            part.nil? || collect_unconditional_expr_reads(part, conditional, reads)
          end
      when KrikriJinja::Nodes::CallExprNode
        collect_unconditional_expr_reads(expr.func, conditional, reads) &&
          expr.args.all? { |arg| collect_unconditional_expr_reads(arg, conditional, reads) } &&
          expr.kwargs.all? { |kwarg| collect_unconditional_expr_reads(kwarg[1], conditional, reads) }
      when KrikriJinja::Nodes::CondExprNode
        collect_unconditional_expr_reads(expr.test, conditional, reads) &&
          collect_unconditional_expr_reads(expr.truthy, true, reads) &&
          ((falsy = expr.falsy).nil? || collect_unconditional_expr_reads(falsy, true, reads))
      when KrikriJinja::Nodes::ConcatNode
        expr.parts.all? { |part| collect_unconditional_expr_reads(part, conditional, reads) }
      else
        false
      end
    end

    # Whether *text* names a gathered fact's top-level injected spelling.
    private def names_top_level_fact?(text : String) : Bool
      text.scan(/ansible_[A-Za-z0-9_]+/).any? { |match| VarSubstitutor.top_level_fact_name?(match[0], @vars) }
    end

    # The same probe for the internal `vars`-dict deprecation (issue
    # #1028): the Origin block of *name*'s own stored value when that
    # value - or a value further down a forwarding chain - READS the
    # `vars` dict (VarSubstitutor.vars_dict_named_in_text?). A chain
    # attributes to the innermost value that names the dict, the same
    # innermost-wins rule the fact reads follow (real templates the chain
    # lazily and tags the reached value's own declaration); a container
    # points at the unique naming leaf. nil when nothing names the dict,
    # several candidates disagree, or the defining site cannot be placed -
    # never mislabel.
    private def re_rendered_var_vars_origin(name : String, seen : Set(String) = Set(String).new) : String?
      return nil unless seen.add?(name)
      value = @vars[name]? || return nil
      host_name = @vars["inventory_hostname"]?.try(&.as_s?)
      case raw = value.raw
      when String
        return nil unless raw.includes?("{{") || raw.includes?("{%")
        return VarSubstitutor.published_var_origin(host_name, name) if VarSubstitutor.vars_dict_named_in_text?(raw)
        origins = referenced_var_names(raw).compact_map { |ref| re_rendered_var_vars_origin(ref, seen) }.uniq!
        origins.size == 1 ? origins[0] : nil
      when Hash, Array
        components = VarSubstitutor.vars_leaf_components(value)
        return nil unless components
        VarSubstitutor.published_var_origin(host_name, name, components)
      end
    end

    # The stored variables a piece of template text references (quoted
    # spans excluded - `lookup('vars', ...)` names a lookup, not a read).
    private def referenced_var_names(text : String) : Array(String)
      no_strings = text.gsub(/'[^']*'|"[^"]*"/, " ")
      no_strings.scan(/[A-Za-z_][A-Za-z0-9_]*/).map(&.[0]).uniq!.select { |token| @vars.has_key?(token) }
    end

    # The read deprecations a template file's AST names: a `play_hosts`
    # read, a top-level fact alias (directly or through another
    # variable's own unrendered value) and the internal `vars` dict.
    # Emission waits for the render outcome because real trips them
    # DURING the render: jinja2 compiles each frame's names into a
    # prologue resolved when the frame's code starts - at top level that
    # covers every name in the file (a dead `{% if %}` branch, a name
    # after a later failure, live-verified against 2.21.6 and stock
    # Jinja 3.1.6 compiled code) - but a `{% for %}`/macro frame's names
    # only resolve when that frame actually runs, so a render that dies
    # before a loop frame ran trips nothing (issue #1167:
    # bramford.apt-sources' sources.list.j2 raised on an undefined
    # `{% for %}` iterable and real printed NO INJECT_FACTS_AS_VARS block
    # for the loop body's fact reads). The gate this probe walks follows
    # frame entry on the render's own engine - loop iterables are
    # evaluated and branch tests answered - so a successful render covers
    # exactly the frames whose code ran. A render that died before a
    # nested frame entered is caught by the same walk when the gate can
    # evaluate the dying expression itself; a death inside a filter, call
    # or loop filter it does not evaluate is covered by `failed`, which
    # keeps every nested frame silent (see #probe_walk). Still open: a
    # loop that ran and THEN failed deeper inside its body.
    #
    # ONE walk serves every kind, because ansible-core keeps the first
    # access of each `Deprecated` tag per templating operation and reports
    # the tripped tags in first-access order: mrlesmithjr.etc-hosts'
    # hosts.j2 loads `ansible_domain` (line 4) and `play_hosts` (line 41)
    # in one root frame, so real printed the INJECT_FACTS_AS_VARS block
    # before the play_hosts one (issue #2251), while a file whose only
    # root-frame load is `play_hosts` and whose fact reads sit in a loop
    # body prints play_hosts first (live-verified against 2.21.6). This
    # walk's visit order IS that access order: a frame's own reads are
    # visited before the nested frames it enters.
    private def emit_template_deprecation_probes(template : KrikriJinja::Nodes::TemplateNode?,
                                                 template_vars : Hash(String, JSON::Any)?,
                                                 template_path : String, failed : Bool) : Nil
      return unless template && template_vars

      file_origin = ErrorBlock.origin_context(File.expand_path(template_path), 0, nil, show_content: false)

      order = [] of Symbol
      fact_origin : String? = nil
      vars_origin : String? = nil
      play_hosts_found = false

      # The play_hosts read deprecation: this render hands the engine its
      # whole variable scope up front with no per-read resolver hook, so
      # the read is detected on the PARSED template instead - a direct
      # `play_hosts` name in the AST is a read, an attribute access
      # (`x.play_hosts`) or a string/comment occurrence is not.
      # ansible-core 2.19.11's Origin here is the template file alone, no
      # line/column.
      #
      # The top-level fact alias read deprecation shares that same
      # file-only Origin (live-verified against 2.21.6: `{{ ansible_os_family
      # }}` in a .j2 renders the INJECT_FACTS_AS_VARS block with `Origin:
      # <file>` and no excerpt - keyed per file, so two hosts rendering the
      # same template warn once).
      #
      # A read reached only through another variable's own value belongs
      # to the SAME templating operation and therefore the same single
      # block: real templates that value lazily at the moment the file
      # reads the variable, so that access warns at the value's DEFINING
      # site - a role default's defaults/main.yml line - and not at this
      # file (issue #961, live-verified against 2.21.6), but only if it
      # is the operation's FIRST fact access. Two separate blocks were
      # printed where real prints one: Anthony25.postfix's
      # `postfix_mailname | default(ansible_fqdn)` both reaches the fact
      # through the default's value and names `ansible_fqdn` directly
      # (issue #1603). Only names the file actually reads are tested, so
      # the scope's eager pre-render cannot produce a warning for a value
      # this template never uses. The path is the one the occurrence being
      # walked subscripts the name with, not the name's first occurrence in
      # the file: a role can read one leaf and then the whole container
      # (`awx_config.ALLOWED_HOSTS[0]` then `awx_config.ALLOWED_HOSTS |
      # join`), and only the leaf the container read reaches names the
      # fact (issue #1819, ben-le.awx_nginx: real Origin'd the block at
      # defaults/main.yml:5:7 for the second read, while this engine kept
      # the first read's fruitless subtree).
      #
      # The internal `vars`-dict deprecation is the same split (issue
      # #1028, ome.debug_dumpallvars' dumpall.j2 `{{ vars | ... }}`): a
      # direct `vars` name in the AST is the read itself, and a read of a
      # variable whose own value reads the dict is attributed to that
      # value's DEFINING site.
      #
      # The matcher never accepts a read, so the walk runs to the end and
      # files each kind's first occurrence in *order* as it meets it.
      record = ->(read : String) do
        if !play_hosts_found && read == "play_hosts"
          play_hosts_found = true
          order << :play_hosts
        end
        if fact_origin.nil?
          if origin = re_rendered_var_fact_origin(read, access: @current_read_path)
            fact_origin = origin
            order << :fact
          elsif VarSubstitutor.top_level_fact_name?(read, template_vars)
            fact_origin = file_origin
            order << :fact
          elsif VarSubstitutor.tagged_read_at?(read, @current_read_path, template_vars)
            # The read reaches a value ansible tagged: a loop item holding
            # one, or a stored variable's tagged member (issue #2451's
            # pure_ftpd `config.j2` `{{ item.value }}` over the config dict
            # a `set_fact:` compiled). The render's Origin is this file,
            # like every other fact read in it.
            fact_origin = file_origin
            order << :fact
          end
        end
        if vars_origin.nil?
          if read == "vars"
            vars_origin = file_origin
            order << :vars
          elsif (origin = re_rendered_var_vars_origin(read))
            vars_origin = origin
            order << :vars
          end
        end
        false
      end
      probe_walk(record, template, failed, track_read_paths: true)

      # An included template runs INSIDE this file's templating operation,
      # and real reports its reads at this file's Origin too - the outer
      # template alone names no fact, so Anthony25.postfix's main.cf
      # (whose `{% include %}` loop is the only fact reader) printed no
      # block at all (issue #1603, live-verified against 2.21.6: a .j2
      # including `{{ ansible_fqdn }}` warns once, Origin the INCLUDING
      # file). Only a completed render's loads count: a crash may have
      # removed an include that recorded its source but never ran. The
      # include executes after this file's own root-frame prologue, so its
      # block follows whatever this file read itself.
      if fact_origin.nil? && !failed
        first_fact_read = ->(read : String) do
          if origin = re_rendered_var_fact_origin(read, access: @current_read_path)
            fact_origin = origin
            true
          elsif VarSubstitutor.top_level_fact_name?(read, template_vars)
            fact_origin = file_origin
            true
          else
            false
          end
        end
        order << :fact if probe_loaded_templates_for_fact(first_fact_read, template_vars, template_path)
      end

      order.each do |kind|
        case kind
        when :play_hosts
          Krikri::ResultDisplay.emit_play_hosts_deprecation(file_origin)
        when :fact
          VarSubstitutor.emit_fact_deprecation(fact_origin)
        when :vars
          VarSubstitutor.emit_vars_dict_deprecation(vars_origin)
        end
      end
    end

    # Whether the parsed template contains a direct read of a name the
    # caller's *matcher* accepts - statement bodies are walked for nested
    # expressions, expressions for their operand/subexpression trees;
    # assignment TARGETS are strings on their nodes, not NameNodes, so
    # `{% set play_hosts = ... %}` marks nothing itself (a later READ of
    # the shadowed name still counts - the shadowing shape is rare enough
    # that real-vs-krikri stays aligned in practice). Text and string
    # constants never count, so a name merely mentioned in prose or inside
    # a quoted literal is not a read. The catch-all `else` keeps an engine
    # adding a node type here from crashing a render over a deprecation
    # scan. Bound names (see #bound_name_matcher) never count either: the
    # construct's own body resolves them to the binding, not to the
    # injected fact of the same spelling.
    private def bound_name_matcher(matcher : String -> Bool, bound : Enumerable(String)) : String -> Bool
      names = bound.to_set
      return matcher if names.empty?
      ->(name : String) { !names.includes?(name) && matcher.call(name) }
    end

    # Issue #1354: `{{ c.key }}` reaches one leaf, while a bare `{{ c }}` or
    # a loop over the whole value reaches every leaf - the two readings
    # must not be confused, since only the first would warn. A walk that
    # wants this records the subscript path of the read being walked at the
    # matcher's call (see #record_read_path); every other probe walk leaves
    # the tracking off and pays nothing.
    @track_read_paths = false
    @read_path_stack = [] of String?
    @current_read_path : Array(String)? = nil

    private def record_read_path : Nil
      # A dynamic subscript (`c[key]`, a slice) names no single leaf; the
      # read then counts as a whole-container one.
      @current_read_path = @read_path_stack.any?(Nil) ? nil : @read_path_stack.compact.reverse!
    end

    private def with_read_path_component(component : String?, & : -> Bool) : Bool
      return yield unless @track_read_paths
      @read_path_stack.push(component)
      begin
        yield
      ensure
        @read_path_stack.pop
      end
    end

    # A dict method that walks stored VALUES makes the receiver a
    # whole-container read: `role_task.data.items()` prints the
    # INJECT_FACTS_AS_VARS block at a fact-reading member's declaration
    # even when the loop body only touches the key (live-verified against
    # 2.21.6, issue #3035), while `.keys()` reads no value and stays
    # narrowed. The method name itself is never a dict member, so drop
    # the attribute component for those materializing methods.
    private def materialized_receiver(func : KrikriJinja::Nodes::ExprNode) : KrikriJinja::Nodes::ExprNode
      getattr = func.as?(KrikriJinja::Nodes::GetattrNode)
      return func unless getattr
      case getattr.attr
      when "items", "values"
        getattr.obj
      else
        func
      end
    end

    private def read_path_component(node : KrikriJinja::Nodes::ExprNode) : String?
      case value = node.as?(KrikriJinja::Nodes::ConstNode).try(&.value)
      when String
        value
      when Int64, Float64, Bool
        value.to_s
      else
        # A name subscript resolves through the scope like jinja's own lookup,
        # so `p[key]` reaches `p['sys']` when key is set to 'sys' - real's lazy
        # container renders only that member (issue #3007).
        if name = node.as?(KrikriJinja::Nodes::NameNode)
          case raw = @vars[name.name]?.try(&.raw)
          when String
            raw
          when Int64
            raw.to_s
          end
        end
      end
    end

    private def template_reads_name?(matcher : String -> Bool, node : KrikriJinja::Nodes::Node,
                                     bound : Set(String) = Set(String).new) : Bool
      case node
      when KrikriJinja::Nodes::NameNode
        record_read_path
        matcher.call(node.name)
      when KrikriJinja::Nodes::TextNode, KrikriJinja::Nodes::ConstNode,
           KrikriJinja::Nodes::InTestNode
        false
      when KrikriJinja::Nodes::TemplateNode
        any_node_reads_name?(matcher, node.body, bound)
      when KrikriJinja::Nodes::OutputNode, KrikriJinja::Nodes::DoNode
        gate_note_crash(node.expr, bound)
        template_reads_name?(matcher, node.expr, bound)
      when KrikriJinja::Nodes::IfNode
        # A branch that never runs still counts its reads (the enclosing
        # frame's entry hoisted them) but hosts no entered frame of its
        # own - same as real, whose `{% if false %}{% for x in ['a'] %}{%
        # endfor %}{% endif %}` never resolves the loop body's names
        # (live-verified against 2.21.6). A test the gate cannot answer
        # keeps every branch after it in play.
        reached = gate_reached?
        any_taken = false
        unknown_test = false
        node.branches.each do |(test, body)|
          return true if template_reads_name?(matcher, test, bound)
          taken_before = any_taken
          branch_live =
            if @gate_collect_all_frames
              true
            elsif !reached || taken_before
              false
            elsif unknown_test
              true
            else
              verdict = (value = gate_eval_pure(test, bound)) ? gate_truthy?(value) : nil
              if verdict.nil?
                unknown_test = true
                true
              else
                any_taken = true if verdict
                verdict
              end
            end
          previous = @gate_live
          @gate_live = branch_live
          begin
            return true if any_node_reads_name?(matcher, body, bound)
          ensure
            @gate_live = previous
          end
        end
        orelse_live = @gate_collect_all_frames || (reached && !any_taken)
        (node.orelse.try do |orelse|
          previous = @gate_live
          @gate_live = orelse_live
          begin
            any_node_reads_name?(matcher, orelse, bound)
          ensure
            @gate_live = previous
          end
        end || false)
      when KrikriJinja::Nodes::ForNode
        # A for target shadows a same-named injected fact for the loop's
        # own body and else block only (Jinja2 loop variables do not leak
        # past the loop): real's template reads the binding there, so
        # `{% for domain in domains %}{{ domain }}` prints no
        # INJECT_FACTS_AS_VARS block even though the facts inject
        # `ansible_domain` (issue #1087, Turgon37.sssd's sssd.conf.j2,
        # live-verified against 2.21.6).
        # The iterable resolves in the ENCLOSING frame's prologue; the
        # loop test, body and else frame only resolve when they run, so
        # the gate answers body/else entry from the iterable itself and a
        # failed render (which may have died inside something the gate
        # cannot evaluate) keeps only the iterable.
        body_matcher = bound_name_matcher(matcher, node.targets.map(&.name))
        body_bound = bound + node.targets.map(&.name).to_set
        body_entered, else_entered =
          @gate_render_failed ? {false, false} : for_frames_entered(node, bound)
        template_reads_name?(matcher, node.iter, bound) ||
          ((body_entered && (node.test.try { |test| template_reads_name?(matcher, test, bound) } || false)) ||
            (body_entered && any_node_reads_name?(body_matcher, node.body, body_bound)) ||
            (else_entered && (node.orelse.try { |orelse| any_node_reads_name?(body_matcher, orelse, body_bound) } || false)))
      when KrikriJinja::Nodes::SetNode
        gate_note_crash(node.expr, bound)
        template_reads_name?(matcher, node.expr, bound) ||
          (node.attr_target.try { |target| template_reads_name?(matcher, target, bound) } || false) ||
          (node.body.try { |body| any_node_reads_name?(matcher, body, bound + node.targets.to_set) } || false) ||
          exprs_read_names?(matcher, node.filter_args, bound) ||
          node.filter_kwargs.any? { |kwarg| template_reads_name?(matcher, kwarg[1], bound) }
      when KrikriJinja::Nodes::AutoescapeNode
        any_node_reads_name?(matcher, node.body, bound)
      when KrikriJinja::Nodes::BlockNode
        # A `{% block %}` tag compiles to its own render level in real
        # (its names never join the enclosing frame's prologue), so a
        # failed render's prologue walk does not descend into one.
        @gate_render_failed ? false : any_node_reads_name?(matcher, node.body, bound)
      when KrikriJinja::Nodes::MacroNode
        return false if @gate_render_failed
        return false unless macro_body_entered?(node)
        # The body runs at the macro's CALL site, not here - its crashes
        # say nothing about the statements after this definition, so the
        # gate's crash note stays off inside it.
        previous_macro = @gate_in_macro
        @gate_in_macro = true
        begin
          node.params.any? { |param| (default = param[1]) && template_reads_name?(matcher, default, bound) } ||
            any_node_reads_name?(bound_name_matcher(matcher, node.params.map(&.[0])), node.body, bound + node.params.map(&.[0]).to_set)
        ensure
          @gate_in_macro = previous_macro
        end
      when KrikriJinja::Nodes::CallNode
        # The call-site expression (macro name and arguments) resolves in
        # the enclosing frame; a `{% call %}` block body is a macro frame
        # of its own.
        template_reads_name?(matcher, node.macro_expr, bound) ||
          exprs_read_names?(matcher, node.args, bound) ||
          node.call_params.any? { |param| (default = param[1]) && template_reads_name?(matcher, default, bound) } ||
          node.kwargs.any? { |kwarg| template_reads_name?(matcher, kwarg[1], bound) } ||
          (!@gate_render_failed &&
            (node.body.try { |body| any_node_reads_name?(bound_name_matcher(matcher, node.call_params.map(&.[0])), body, bound + node.call_params.map(&.[0]).to_set) } || false))
      when KrikriJinja::Nodes::FilterBlockNode
        # jinja2 hoists a filter/set block's body names into the
        # enclosing frame's prologue, same as `{% with %}` - live-verified
        # against stock Jinja 3.1.6 - so both modes descend.
        template_reads_name?(matcher, node.filter, bound) || any_node_reads_name?(matcher, node.body, bound)
      when KrikriJinja::Nodes::WithNode
        node.bindings.any? { |binding| template_reads_name?(matcher, binding[1], bound) } ||
          any_node_reads_name?(bound_name_matcher(matcher, node.bindings.map(&.[0])), node.body, bound + node.bindings.map(&.[0]).to_set)
      when KrikriJinja::Nodes::IncludeNode, KrikriJinja::Nodes::ExtendsNode, KrikriJinja::Nodes::ImportNode
        # The include machinery resolves its template name at runtime,
        # outside the enclosing frame's prologue.
        @tree_reads_other_files = true
        @gate_render_failed ? false : template_reads_name?(matcher, node.template, bound)
      when KrikriJinja::Nodes::ListExprNode, KrikriJinja::Nodes::TupleExprNode
        exprs_read_names?(matcher, node.items, bound)
      when KrikriJinja::Nodes::ConcatNode
        exprs_read_names?(matcher, node.parts, bound)
      when KrikriJinja::Nodes::DictExprNode
        exprs_read_names?(matcher, node.keys, bound) || exprs_read_names?(matcher, node.values, bound)
      when KrikriJinja::Nodes::BinOpNode
        template_reads_name?(matcher, node.left, bound) || template_reads_name?(matcher, node.right, bound)
      when KrikriJinja::Nodes::UnaryOpNode
        template_reads_name?(matcher, node.operand, bound)
      when KrikriJinja::Nodes::CompareNode
        template_reads_name?(matcher, node.left, bound) || exprs_read_names?(matcher, node.comparators, bound)
      when KrikriJinja::Nodes::FilterNode, KrikriJinja::Nodes::TestNode
        template_reads_name?(matcher, node.target, bound) ||
          exprs_read_names?(matcher, node.args, bound) ||
          node.kwargs.any? { |kwarg| template_reads_name?(matcher, kwarg[1], bound) }
      when KrikriJinja::Nodes::GetattrNode
        with_read_path_component(node.attr) { template_reads_name?(matcher, node.obj, bound) }
      when KrikriJinja::Nodes::GetitemNode
        with_read_path_component(read_path_component(node.key)) { template_reads_name?(matcher, node.obj, bound) } ||
          template_reads_name?(matcher, node.key, bound)
      when KrikriJinja::Nodes::SliceNode
        with_read_path_component(nil) { template_reads_name?(matcher, node.obj, bound) } ||
          (node.start.try { |expr| template_reads_name?(matcher, expr, bound) } || false) ||
          (node.stop.try { |expr| template_reads_name?(matcher, expr, bound) } || false) ||
          (node.step.try { |expr| template_reads_name?(matcher, expr, bound) } || false)
      when KrikriJinja::Nodes::CallExprNode
        template_reads_name?(matcher, materialized_receiver(node.func), bound) ||
          exprs_read_names?(matcher, node.args, bound) ||
          node.kwargs.any? { |kwarg| template_reads_name?(matcher, kwarg[1], bound) }
      when KrikriJinja::Nodes::CondExprNode
        template_reads_name?(matcher, node.test, bound) ||
          template_reads_name?(matcher, node.truthy, bound) ||
          (node.falsy.try { |expr| template_reads_name?(matcher, expr, bound) } || false)
      else
        false
      end
    end

    private def any_node_reads_name?(matcher : String -> Bool, body : Array(KrikriJinja::Nodes::Node),
                                     bound : Set(String) = Set(String).new) : Bool
      body.any? { |child| template_reads_name?(matcher, child, bound) }
    end

    private def exprs_read_names?(matcher : String -> Bool, exprs : Array(KrikriJinja::Nodes::ExprNode),
                                  bound : Set(String) = Set(String).new) : Bool
      exprs.any? { |expr| template_reads_name?(matcher, expr, bound) }
    end

    # Jinja2's compiler hoists the `resolve()` call of every name a frame
    # loads to that frame's ENTRY (compiler.py's enter_frame), and the
    # deprecation tag fires when the tagged value is ACCESSED - so a read
    # inside a `{% for %}` body only warns when the loop really iterates,
    # an uncalled macro's body warns never, a frame under a branch that
    # never runs or after the spot the render dies at warns never, and a
    # root-frame read warns even when the render dies before its
    # expression runs (all live-verified against 2.21.6). bramford.
    # apt-sources' sources.list.j2 reads `ansible_distribution_release`
    # inside `{% for repo in apt_sources_repos %}`; off Debian/Ubuntu
    # hosts the render dies on the undefined iterable at the loop header,
    # the body frame never enters, and real prints no
    # INJECT_FACTS_AS_VARS block at the file where this engine printed one
    # (issue #1179, previously #1097).
    @frame_gate_engine : KrikriJinja::Engine? = nil
    @frame_gate_scope : Hash(String, KrikriJinja::AnyValue)? = nil
    @frame_gate_names : Set(String)? = nil
    @frame_gate_bound = Set(String).new
    @for_entry_memo = {} of KrikriJinja::Nodes::ForNode => {Bool, Bool}

    # True while a walk is collecting the NAME SET a file may read
    # (see #collect_template_names) rather than answering "does the render
    # really reach this read". Every frame counts as entered there: a name
    # bound nowhere but inside a loop or branch is still one this file may
    # read, and the frame gate's answer at that point describes nobody's
    # render (no engine or scope is armed yet).
    @gate_collect_all_frames = false

    # Set by the walk when it reaches an include/import/extends: that file's
    # own reads are invisible to this template's AST (see
    # #template_reads_other_files?).
    @tree_reads_other_files = false

    # Walk-position state for the same gate. @gate_dead sticks once the
    # render has died at an earlier spot (nothing after it runs);
    # @gate_live is the branch context a statement sits in, restored when
    # the branch walk ends; @gate_in_macro suppresses crash detection
    # inside macro bodies (they run at their CALL site, not where the
    # definition sits); @gate_render_failed is set for the walk a failed
    # render emits, where a nested frame the gate could not prove entered
    # (a death inside a filter or call the gate does not evaluate) must
    # stay silent. Every unknown answer keeps the old warn-everything
    # behavior - only provably unentered frames are dropped.
    @gate_dead = false
    @gate_live = true
    @gate_in_macro = false
    @gate_render_failed = false

    # Names that only exist inside the render's runtime context (loop
    # bindings and macro specials) or that reach controller-side effects
    # (lookups): an expression naming one is never probed standalone.
    GATE_CONTEXT_NAMES = Set{"loop", "super", "self", "caller", "varargs",
                             "kwargs", "namespace", "lookup", "query"}

    # One deprecation probe walk: resets the frame gate's walk-position
    # state and scans the whole template for a read the matcher accepts.
    # *track_read_paths* makes the matcher see the subscript path of the
    # read it is asked about (see #record_read_path).
    private def probe_walk(matcher : String -> Bool, template : KrikriJinja::Nodes::TemplateNode,
                           failed : Bool = false, track_read_paths : Bool = false) : Bool
      previous_dead, previous_live, previous_macro, previous_failed =
        @gate_dead, @gate_live, @gate_in_macro, @gate_render_failed
      previous_track = @track_read_paths
      @gate_dead, @gate_live, @gate_in_macro, @gate_render_failed = false, true, false, failed
      @track_read_paths = track_read_paths
      @read_path_stack.clear
      begin
        template_reads_name?(matcher, template)
      ensure
        @gate_dead, @gate_live, @gate_in_macro, @gate_render_failed =
          previous_dead, previous_live, previous_macro, previous_failed
        @track_read_paths = previous_track
        @read_path_stack.clear
      end
    end

    # Walks the include/import/extends files this render loaded, in load
    # order, looking for the fact read the outer template's own AST does
    # not name. Real renders them inside the outer file's templating
    # operation, so the read still warns with the outer file's Origin (or
    # the reached value's declaration) and the whole render keeps ONE
    # block - Anthony25.postfix's main.cf names no fact itself, only its
    # included parts do (issue #1603).
    private def probe_loaded_templates_for_fact(matcher : String -> Bool,
                                                template_vars : Hash(String, JSON::Any),
                                                template_path : String) : Bool
      options = @render_lexer_options
      loader = @template_loader
      return false unless options && loader
      # Arming each include replaces the gate's per-file state; the probes
      # that still walk THIS template afterwards must see its own again.
      previous_bound = @frame_gate_bound
      previous_names = @frame_gate_names
      previous_for_entry = @for_entry_memo
      begin
        outer_path = File.expand_path(template_path)
        parsed = [] of KrikriJinja::Nodes::TemplateNode
        loader.resolved_templates.each do |include_path|
          next if include_path == outer_path
          next unless File.file?(include_path)
          content = begin
            File.read(include_path)
          rescue IO::Error
            next
          end
          include_template = begin
            KrikriJinja::Parser.parse(content, options)
          rescue KrikriJinja::TemplateError
            next
          end
          parsed << include_template
        end
        return false if parsed.empty?

        # A macro body counts as entered when its NAME is read somewhere in
        # the render (see #macro_body_entered?), and a `{% from ... import %}`
        # splits the two: the call sits in the outer file, the body lives in
        # the imported one. Arming each file on its own names would leave
        # every imported macro looking never-called, so its fact reads - the
        # ISU-Ansible.realmd role's `vars/RedHat.yml` value reached through
        # the `realmd_defaults[key]` read inside its imported `body_option`
        # macro, issue #1861 - stayed invisible. The set therefore spans
        # every file this render loaded, the same over-approximation
        # #prepare_frame_gate already documents. With no set armed while
        # collecting, every macro body is walked, so the result cannot depend
        # on where in a file a called macro's definition sits.
        shared_names = (previous_names || Set(String).new).dup
        @frame_gate_names = nil
        parsed.each { |include_template| collect_template_names(include_template, shared_names) }
        parsed.each do |include_template|
          # The include has its own bindings and macros; the scope it
          # resolves against is the outer render's.
          if engine = @frame_gate_engine
            prepare_frame_gate(engine, template_vars, include_template, shared_names)
          end
          return true if probe_walk(matcher, include_template, false, track_read_paths: true)
        end
        false
      ensure
        @frame_gate_bound = previous_bound
        @frame_gate_names = previous_names
        @for_entry_memo = previous_for_entry
      end
    end

    # Arms the frame-entry gate for one render: the engine and scope the
    # render itself will use (so the gate's answers match it exactly), and
    # every name the template reads anywhere. A macro body counts as
    # entered when its name appears in that set somewhere - an
    # over-approximation of a real call, which is the safe direction here:
    # it keeps today's warn-everything behavior for shapes the gate cannot
    # prove dead. *names* lets a caller that already collected the set
    # across several files (see #probe_loaded_templates_for_fact) hand it
    # in instead of collecting this file's own again.
    private def prepare_frame_gate(engine : KrikriJinja::Engine,
                                   template_vars : Hash(String, JSON::Any),
                                   template : KrikriJinja::Nodes::TemplateNode,
                                   names : Set(String)? = nil) : Nil
      @frame_gate_engine = engine
      @frame_gate_scope = template_vars.transform_values { |value| engine_scope_value(value) }
      @gate_render_failed = false
      bound = Set(String).new
      collect_frame_bound_names(template.body, bound)
      @frame_gate_bound = bound
      names ||= Set(String).new
      collect_template_names(template, names)
      @frame_gate_names = names
      @for_entry_memo.clear
    end

    # Adds every name one template reads to *names*; the walk never stops
    # early, so it collects the whole set.
    private def collect_template_names(template : KrikriJinja::Nodes::TemplateNode,
                                       names : Set(String)) : Nil
      previous_collect = @gate_collect_all_frames
      @gate_collect_all_frames = true
      begin
        probe_walk(->(name : String) { names << name; false }, template)
      ensure
        @gate_collect_all_frames = previous_collect
      end
    end

    # Every name a statement in this template binds for the render's own
    # scope: a `{% set %}` target, an `{% import %}` alias, a loop/with/
    # call target, a macro param. The gate must never probe an expression
    # naming one - real resolves it to the binding, while standalone
    # evaluation against the pre-render scope reads an undefined the
    # render never sees, marks the render dead, and drops deprecations
    # the template really prints (live-verified against 2.21.6: `{% set
    # x = 1 %}{{ x }}{% for i in ['a'] %}{{ ansible_distribution }}{%
    # endfor %}` warns, and only the set made this engine silent). A set
    # under a branch that may never run counts too: that only keeps the
    # warn-everything answer for a name the gate cannot prove.
    private def collect_frame_bound_names(nodes : Array(KrikriJinja::Nodes::Node), bound : Set(String)) : Nil
      nodes.each do |node|
        case node
        when KrikriJinja::Nodes::SetNode
          bound.concat(node.targets)
          node.body.try { |body| collect_frame_bound_names(body, bound) }
        when KrikriJinja::Nodes::ForNode
          collect_target_names(node.targets, bound)
          collect_frame_bound_names(node.body, bound)
          node.orelse.try { |orelse| collect_frame_bound_names(orelse, bound) }
        when KrikriJinja::Nodes::IfNode
          node.branches.each { |(_, branch)| collect_frame_bound_names(branch, bound) }
          node.orelse.try { |orelse| collect_frame_bound_names(orelse, bound) }
        when KrikriJinja::Nodes::MacroNode
          bound.concat(node.params.map(&.[0]))
          collect_frame_bound_names(node.body, bound)
        when KrikriJinja::Nodes::WithNode
          bound.concat(node.bindings.map(&.[0]))
          collect_frame_bound_names(node.body, bound)
        when KrikriJinja::Nodes::CallNode
          bound.concat(node.call_params.map(&.[0]))
          node.body.try { |body| collect_frame_bound_names(body, bound) }
        when KrikriJinja::Nodes::ImportNode
          bound.concat(node.names.map(&.[1]))
        when KrikriJinja::Nodes::BlockNode, KrikriJinja::Nodes::AutoescapeNode,
             KrikriJinja::Nodes::FilterBlockNode
          collect_frame_bound_names(node.body, bound)
        end
      end
    end

    # A tuple-unpacking loop target (`{% for k, v in dict %}`) binds its
    # children too.
    private def collect_target_names(targets : Array(KrikriJinja::TargetSpec), bound : Set(String)) : Nil
      targets.each do |target|
        bound << target.name
        target.children.try { |children| collect_target_names(children, bound) }
      end
    end

    private def macro_body_entered?(node : KrikriJinja::Nodes::MacroNode) : Bool
      names = @frame_gate_names || return true
      names.includes?(node.name)
    end

    # Whether the statements the walk is at are ones the render can still
    # reach: false once it died earlier, or inside a branch that never
    # runs. Root-frame reads count regardless (their names resolve at the
    # root frame's entry), this only gates nested-frame entry.
    private def gate_reached? : Bool
      @gate_live && !@gate_dead
    end

    # Whether the render enters this loop's body frame (at least one
    # iteration) and its else frame (zero iterations) - the frames whose
    # entry hoists their reads. A `{% for x in xs if test %}` filter is
    # ignored, so a body the filter empties still counts: only provably
    # unentered frames are dropped.
    private def for_frames_entered(node : KrikriJinja::Nodes::ForNode, bound : Set(String)) : {Bool, Bool}
      return {true, true} if @gate_collect_all_frames

      memoized = @for_entry_memo[node]?
      return memoized if memoized

      engine = @frame_gate_engine
      scope = @frame_gate_scope
      entry =
        if !gate_reached? || engine.nil? || scope.nil?
          {false, false}
        elsif gate_impure?(node.iter, bound)
          # The iterable reads a name an enclosing frame binds (a nested
          # loop's outer item) or calls into a lookup, which standalone
          # evaluation cannot reproduce - keep the count-everything
          # behavior.
          {true, true}
        else
          iter_frame_entry(engine, scope, node)
        end
      @for_entry_memo[node] = entry
      entry
    end

    private def iter_frame_entry(engine : KrikriJinja::Engine, scope : Hash(String, KrikriJinja::AnyValue),
                                 node : KrikriJinja::Nodes::ForNode) : {Bool, Bool}
      iter = begin
        engine.evaluate_parsed(node.iter, scope)
      rescue error : KrikriJinja::TemplateError
        # An undefined iterable raises the same Undefined kind the render
        # dies on at this very header (the #1179 shape): neither frame
        # enters and nothing after the loop runs either. Any other failure
        # is left to the count-everything behavior rather than risking
        # silencing a read real warns about.
        if error.kind == KrikriJinja::ErrorKind::Undefined
          @gate_dead = true
          return {false, false}
        end
        return {true, true}
      rescue
        return {true, true}
      end

      # Mirrors the engine's own render_for itemization, only for
      # emptiness: body entered iff at least one item exists, else frame
      # entered iff none does.
      items =
        case raw = iter.raw
        when Array                       then raw.size
        when Hash                        then raw.size
        when String                      then raw.size
        when KrikriJinja::TupleValue     then raw.items.size
        when KrikriJinja::GeneratorValue then raw.materialize.size
        when KrikriJinja::Undefined      then 0
        else
          # render_for raises "<Type> is not iterable" at this header for
          # every other value - the loop never runs.
          @gate_dead = true
          return {false, false}
        end
      items > 0 ? {true, false} : {false, true}
    end

    # Notes the render's death at *expr* when the expression is a shape
    # this gate can evaluate for itself: only probe-able expressions (no
    # calls, no filters/tests - those can run controller-side effects or
    # live in role-local plugins) naming nothing the render binds at
    # runtime. Anything else keeps walking as if still reached.
    private def gate_note_crash(expr : KrikriJinja::Nodes::ExprNode, bound : Set(String)) : Nil
      return unless gate_reached?
      gate_eval_pure(expr, bound)
    end

    # Evaluates a probe-able expression on the render's own engine and
    # scope; nil when the gate cannot speak for it. A strict-undefined
    # result raises the same kind the render dies on - statements after
    # this expression never run (live-verified against 2.21.6: a template
    # `{{ missing }}{% for x in ['a'] %}{{ ansible_x }}{% endfor %}` stays
    # silent where the loop alone warns).
    private def gate_eval_pure(expr : KrikriJinja::Nodes::ExprNode, bound : Set(String)) : KrikriJinja::AnyValue?
      return nil if @gate_in_macro || gate_impure?(expr, bound)
      engine = @frame_gate_engine
      scope = @frame_gate_scope
      return nil unless engine && scope
      begin
        engine.evaluate_parsed(expr, scope)
      rescue error : KrikriJinja::TemplateError
        @gate_dead = true if error.kind == KrikriJinja::ErrorKind::Undefined
        nil
      rescue
        nil
      end
    end

    # Whether standalone evaluation of *expr* could misrepresent the
    # render: it names something the runtime binds (or a lookup), or it
    # contains a node kind whose evaluation this gate does not vouch for.
    private def gate_impure?(expr : KrikriJinja::Nodes::ExprNode, bound : Set(String)) : Bool
      return true unless gate_probe_expr?(expr)
      template_reads_name?(->(name : String) {
        bound.includes?(name) || @frame_gate_bound.includes?(name) || GATE_CONTEXT_NAMES.includes?(name)
      }, expr)
    end

    # The expression kinds whose evaluation is side-effect-free and
    # self-contained: names, literals, attribute/key access and the
    # operators over them. Filters, tests and calls are excluded - a
    # role-local filter or a lookup runs controller-side work - except
    # `pytruthy`, this engine's own pure truthiness wrapper around every
    # `{% if %}`/`{% elif %}` condition (see #rewrite_jinja_compat).
    private def gate_probe_expr?(expr : KrikriJinja::Nodes::ExprNode) : Bool
      case expr
      when KrikriJinja::Nodes::ConstNode, KrikriJinja::Nodes::NameNode
        true
      when KrikriJinja::Nodes::FilterNode
        expr.name == "pytruthy" && gate_probe_expr?(expr.target) &&
          expr.args.all? { |arg| gate_probe_expr?(arg) } &&
          expr.kwargs.all? { |kwarg| gate_probe_expr?(kwarg[1]) }
      when KrikriJinja::Nodes::GetattrNode
        gate_probe_expr?(expr.obj)
      when KrikriJinja::Nodes::GetitemNode
        gate_probe_expr?(expr.obj) && gate_probe_expr?(expr.key)
      when KrikriJinja::Nodes::SliceNode
        gate_probe_expr?(expr.obj) &&
          gate_probe_optional?(expr.start) &&
          gate_probe_optional?(expr.stop) &&
          gate_probe_optional?(expr.step)
      when KrikriJinja::Nodes::BinOpNode
        gate_probe_expr?(expr.left) && gate_probe_expr?(expr.right)
      when KrikriJinja::Nodes::UnaryOpNode
        gate_probe_expr?(expr.operand)
      when KrikriJinja::Nodes::CompareNode
        gate_probe_expr?(expr.left) && expr.comparators.all? { |comparator| gate_probe_expr?(comparator) }
      when KrikriJinja::Nodes::CondExprNode
        gate_probe_expr?(expr.test) && gate_probe_expr?(expr.truthy) &&
          gate_probe_optional?(expr.falsy)
      when KrikriJinja::Nodes::ListExprNode, KrikriJinja::Nodes::TupleExprNode
        expr.items.all? { |item| gate_probe_expr?(item) }
      when KrikriJinja::Nodes::DictExprNode
        expr.keys.all? { |key| gate_probe_expr?(key) } && expr.values.all? { |value| gate_probe_expr?(value) }
      when KrikriJinja::Nodes::ConcatNode
        expr.parts.all? { |part| gate_probe_expr?(part) }
      else
        false
      end
    end

    # An absent optional subexpression constrains nothing.
    private def gate_probe_optional?(expr : KrikriJinja::Nodes::ExprNode?) : Bool
      return true if expr.nil?
      gate_probe_expr?(expr)
    end

    # Truthiness for a gate-evaluated branch test, with only clearly
    # falsy values answered false - everything else counts as true so an
    # undecided branch keeps today's warn-everything behavior.
    private def gate_truthy?(value : KrikriJinja::AnyValue) : Bool
      case raw = value.raw
      when Nil                     then false
      when Bool                    then raw
      when Int64, Float64          then raw != 0
      when String                  then !raw.empty?
      when Array                   then !raw.empty?
      when Hash                    then !raw.empty?
      when KrikriJinja::TupleValue then !raw.items.empty?
      when KrikriJinja::Undefined  then false
      else
        true
      end
    end

    # Engine-scope conversion for the template render's variable loading.
    # The plain-JSON path is KrikriJinja.from_json_any unchanged; a
    # UNDEFINED_LEAF_MARKER-wrapped leaf (JinjaRenderer's defer-walk) is
    # loaded as a strict chainable Undefined carrying the walk's own
    # real-Ansible message instead. That is what real ansible-core 2.19
    # hands the template engine for a var whose value chain bottoms out at
    # a name set nowhere (rounds 5300003 wasilak.centos-hashiui /
    # 5300004 SathiyarajPeriyannan.vsphere): touching it inside the
    # template fails the task with exactly that innermost message
    # (`'bind_addr' is undefined`), an untouched sibling leaf still never
    # renders strictly (the round-952484 laziness), and the undefined
    # consumers in between behave like Ansible's too - `| default('x')`
    # falls through, `is defined` is False (live-verified vs 2.19.11),
    # and stringification raises rather than printing the raw text.
    private def engine_scope_value(value : JSON::Any) : KrikriJinja::AnyValue
      case raw = value.raw
      when Array
        KrikriJinja::AnyValue.new(raw.map { |item| engine_scope_value(item) })
      when Hash
        converted = {} of String => KrikriJinja::AnyValue
        raw.each { |key, item| converted[key] = engine_scope_value(item) }
        KrikriJinja::AnyValue.new(converted)
      when String
        # The template action's variable scope sees the same _OmitType
        # object ordinary renders do, not the internal sentinel string
        # that marks an omitted whole-value param (issue #3699).
        return KrikriJinja::AnyValue.new(Krikri::OmitValue::INSTANCE) if raw == Krikri::OMIT_SENTINEL
        # The template action's variable scope sees the same temporal wire
        # markers as ordinary renders (issue #3626): decode them to the
        # native date/datetime host object before falling back to JSON.
        if info = Krikri.temporal_wire_info(raw)
          if host = JinjaDateTime.host_value(info[:kind], info[:iso])
            return host
          end
        end
        if message = Krikri.undefined_leaf_message?(raw)
          undefined = KrikriJinja::StrictUndefined.new(nil, chainable: true)
          undefined.hint = message
          KrikriJinja::AnyValue.new(undefined)
        else
          KrikriJinja.from_json_any(value)
        end
      else
        KrikriJinja.from_json_any(value)
      end
    end

    # Ansible's template action builds the Jinja include search path and
    # mutates `ansible_search_path` in one step
    # (`plugins/action/template.py`):
    #
    #   searchpath = task_vars.get('ansible_search_path', [])
    #   searchpath.extend([self._loader._basedir, os.path.dirname(source)])
    #   for p in searchpath: [p/templates, p]
    #
    # The extend happens IN PLACE on task_vars' list object before task_vars
    # is copied for the render, so a template that reads `ansible_search_path`
    # sees the appended basedir and template directory. An absent list stays
    # unbound there (the extend target is a fresh local list, never stored
    # back), so only an existing list is mutated; the loader still searches
    # the basedir and template directory. A play task's list is just the
    # playbook dir, so its `templates/` subdir comes BEFORE the template's own
    # directory - a `{% include "inc.j2" %}` inside
    # `<pb>/roles/r/templates/x.j2` resolves to `<pb>/templates/inc.j2` when
    # both exist (live-verified vs 2.21.6). A role task's list adds the role
    # root and its tasks/ dir, which is how a role template can include a
    # file shipped in the playbook's own templates/ dir at all. Duplicates
    # are kept: real's TemplateNotFound message prints the list verbatim,
    # duplicates and all.
    private def extend_ansible_search_path(template_path : String) : Array(String)
      source_dir = File.dirname(File.expand_path(template_path))
      appended = [] of String
      if basedir = playbook_basedir
        appended << basedir
      end
      appended << source_dir

      if paths = @vars["ansible_search_path"]?.try(&.as_a?)
        appended.each { |entry| paths << JSON::Any.new(entry) }
        paths.compact_map(&.as_s?)
      else
        appended
      end
    end

    # Loader holding Ansible's own template search path for an
    # `{% include %}`/`{% import %}`/`{% extends %}` name. The engine's
    # default loader searches only the CWD, so the action plugin hands it
    # this one; the ORDER is what decides which of two same-named files
    # wins, so it is built exactly the way ansible-core's template action
    # does (`plugins/action/template.py`): every entry expanded to
    # `<p>/templates` then `<p>`.
    private def build_template_loader(stack : Array(String),
                                      newline_mark_options : KrikriJinja::LexerOptions? = nil) : TemplateSearchPathLoader
      searchpaths = [] of String
      stack.each do |entry|
        expanded = File.expand_path(entry)
        searchpaths << File.join(expanded, "templates")
        searchpaths << expanded
      end
      TemplateSearchPathLoader.new(searchpaths, newline_mark_options)
    end

    # Ansible's `self._loader._basedir`: the directory the playbook was
    # loaded from (`playbook_dir` in the task vars).
    private def playbook_basedir : String?
      dir = @vars["playbook_dir"]?.try(&.as_s?)
      dir && !dir.empty? ? dir : nil
    end

    # Jinja2's FileSystemLoader wording for a name no search path holds:
    # `f"{template!r} not found in search {plural}: {paths_str}"` with
    # `paths_str = ", ".join(repr(p) for p in self.searchpath)`, which
    # ansible-core wraps as "Error rendering template: <that>". Python's
    # repr() of a path is that same single-quoted form here: every search
    # path is an absolute filesystem path, with no quote to escape.
    private def template_missing_wording(name : String, paths : Array(String)) : String
      plural = paths.size == 1 ? "path" : "paths"
      listed = paths.map { |path| "'#{path}'" }.join(", ")
      "Error rendering template: '#{name}' not found in search #{plural}: #{listed}"
    end

    # The engine message with the attribute-miss rewording (Jinja's
    # "'dict object' has no attribute 'x'" becomes ansible-core's
    # "object of type 'dict' has no attribute 'x'"); line_prefix false
    # drops TemplateError's "line N: " wrapper (the bare ansible-core
    # wording for an undefined-variable failure carries no line info,
    # unlike a template syntax error which keeps it).
    private def ansible_wording(ex : KrikriJinja::TemplateError, line_prefix : Bool) : String
      return Krikri.jinja_attribute_miss_wording(ex) unless line_prefix
      base = ex.message || "template render failed"
      Krikri.jinja_attribute_miss_wording(base)
    end

    # The JSON scope payload #prepare_template_vars_json builds for the
    # krikri-jinja render path: Ansible templates a role default's own value
    # recursively, so a default that is itself an unrendered expression
    # resolves before the template sees it.
    #
    # The re-render MUST be JinjaRenderer.rerender_nested_templates, not a
    # local string-only walk: a nested leaf whose whole value is one `{{ }}`
    # expression that evaluates to a container (jtyr.motd's third
    # motd_info__default entry, Oefenweb.sudoers' `sudoers_sudoers:
    # {privileges: "{{ ... }}"}`) has to come out as a REAL dict/list, not
    # the substituted string form of one - substitute always returns a
    # String, so a walk that stops at substitution left sudoers_sudoers
    # .privileges as the text "[{...}]" and the template's `{% for item in
    # ... %}{{ item.name }}` iterated its CHARACTERS ("object of type 'str'
    # has no attribute 'name'" - rounds 975058/975059/975081, same root
    # cause as the engine-scope conversion's render_pure_mustache_value).
    # defer_unresolved keeps this path's existing laziness: a leaf that
    # references an undefined variable stays raw until a template that
    # actually reads it fails, like Ansible - with one upgrade for the
    # chain-undefined leaf shape, see #engine_scope_value and the
    # deferred_leaves collection below: the leaf loads into the engine
    # scope as the message-carrying strict Undefined real 2.19.11 would
    # have instead of silently-renderable raw text (rounds 5300003
    # wasilak.centos-hashiui / 5300004 SathiyarajPeriyannan.vsphere).

    # The stored names this render can reach, from the template's own AST, or
    # nil when one file cannot answer it. An include/import/extends loads a
    # file whose reads are only known during the render, and a read in
    # FULL_SCOPE_NAMES reaches every stored name; both fall back to preparing
    # the entire scope, the way every template did before issue #2049.
    private def prepared_var_names(template : KrikriJinja::Nodes::TemplateNode?) : Set(String)?
      return nil unless template
      return nil if template_reads_other_files?(template)

      names = Set(String).new
      collect_template_names(template, names)
      names.any? { |name| FULL_SCOPE_NAMES.includes?(name) } ? nil : names
    end

    # Names whose read needs the whole stored scope prepared up front. Only
    # the `vars` dict: it reaches every stored name through one plain JSON
    # snapshot, so a template that names it must see a complete one.
    # `lookup`/`query` reach stored names by string too, but those reads
    # resolve lazily instead (see #lazily_scoped?) - preparing the whole
    # scope for them ran controller-side lookups the render never needed
    # (issue #2945).
    FULL_SCOPE_NAMES = Set{"vars"}

    # Names whose read reaches stored variables BY STRING, so the file can
    # read one its AST does not mention: `lookup('vars', name)`, or a lookup
    # plugin handed the whole scope. Such a file keeps the unread names out
    # of the engine scope and resolves one when it is actually read, the way
    # real templates a variable where a template uses it (issue #2945).
    LAZY_SCOPE_NAMES = Set{"lookup", "query", "q"}

    private def lazily_scoped?(names : Set(String)) : Bool
      names.any? { |name| LAZY_SCOPE_NAMES.includes?(name) }
    end

    # Whether this file hands its render to another template file (include,
    # import, extends). The walk runs with no gate armed so a macro body in
    # any position is visited, the same over-approximation the deprecation
    # probes use.
    private def template_reads_other_files?(template : KrikriJinja::Nodes::TemplateNode) : Bool
      previous_engine = @frame_gate_engine
      previous_scope = @frame_gate_scope
      previous_names = @frame_gate_names
      @frame_gate_engine = nil
      @frame_gate_scope = nil
      @frame_gate_names = nil
      @tree_reads_other_files = false
      begin
        probe_walk(->(_name : String) { false }, template)
        @tree_reads_other_files
      ensure
        @frame_gate_engine = previous_engine
        @frame_gate_scope = previous_scope
        @frame_gate_names = previous_names
      end
    end

    # The scope one template render resolves against. #vars is every stored
    # name with the ones the AST does not read left RAW (what the file's
    # deprecation probes, the frame gate and Ansible's formatting consult);
    # #engine_vars is only the names the AST reads, prepared, because real
    # ansible-core templates a variable only where a template uses it -
    # preparing the whole scope up front ran controller-side lookups the
    # render never needed (issue #2945).
    private class TemplateRenderScope
      getter vars : Hash(String, JSON::Any)
      getter engine_vars : Hash(String, JSON::Any)
      # Supplied for the names #engine_vars leaves out.
      getter resolver : KrikriJinja::VariableResolver?
      # The whole stored scope, with the deferred names prepared on the spot,
      # for a reader that can touch any name (a lookup plugin, a nested
      # template). nil when the eager walk already prepared everything.
      getter whole_scope_source : Proc(Hash(String, JSON::Any))?

      def initialize(@vars : Hash(String, JSON::Any),
                     @engine_vars : Hash(String, JSON::Any),
                     @resolver : KrikriJinja::VariableResolver? = nil,
                     @whole_scope_source : Proc(Hash(String, JSON::Any))? = nil)
      end
    end

    # Supplies a stored name the template reaches only by string: the render
    # leaves it out of the scope and this prepares it at the read, the way
    # real templates a variable where a template uses it (issue #2945). No
    # cache: real templates the value again on a second read, so a
    # side-effecting value's lookup runs once per read there too
    # (live-verified vs 2.21.6: a `lookup('vars', name)` printed twice ran
    # its `pipe` lookup twice).
    private class DeferredTemplateVars < KrikriJinja::VariableResolver
      def initialize(&@preparation : String -> KrikriJinja::AnyValue?)
      end

      def resolve(name : String) : KrikriJinja::AnyValue?
        @preparation.call(name)
      end
    end

    # *template* is this render's parsed file; nil when it did not parse, in
    # which case the whole scope is prepared as before - the render never gets
    # far enough to read any of it.
    #
    # Only the names the template can read are re-rendered up front. Real
    # ansible-core templates a variable's value where the template USES it,
    # so re-rendering the whole scope ran controller-side effects of values
    # this template never reads: a play var holding
    # `{{ lookup('kpg_sideeffect') }}` beside a plain template wrote the
    # lookup's side-effect file on krikri's host and left real ansible's
    # clean (kpg issue #2049). A lookup/query in the file reaches stored
    # names BY NAME, and those resolve lazily instead of widening the eager
    # preparation back to the whole scope (issue #2945).
    private def prepare_template_vars_json(template_path : String,
                                           template : KrikriJinja::Nodes::TemplateNode? = nil,
                                           metadata_src : String = template_path,
                                           metadata_dest : String? = nil) : TemplateRenderScope
      prepared_names = prepared_var_names(template)
      substitutor = VarSubstitutor.new(vars: @vars)
      # Strict-undefined COLLECTION for this render's walk (defer_unresolved
      # + a non-nil deferred_leaves tells JinjaRenderer to mark leaves that
      # bottom out at a name set nowhere instead of raising): the marked
      # leaves load into the engine scope as strict Undefineds via
      # #engine_scope_value, so only templates that actually read them
      # fail - template:, not an arg-finalization walk. This is real
      # ansible-core 2.19's lazily-templated scope for the variables of a
      # template: task (rounds 5300003/5300004).
      deferred_leaves = {} of String => String
      # Unsafe gate (VarSubstitutor.resolved_var_name?, the same per-host
      # registry every other re-render site consults): a name published by
      # build_vars_context as execution-resolved (register:/set_fact:/a
      # gathered fact) holds VERBATIM content, not a template level. The
      # re-render below re-scanned `r.stdout`'s hostile
      # `{{ lookup('pipe', ...) }}` text as template source and executed
      # the lookup on the CONTROLLER - a `template:` task (or a `{%
      # include %}`/`{% import %}` sub-template reached through one) gave
      # a hostile target code execution. The value-level text registry
      # (UnsafeValues.unsafe_text?, checked inside
      # JinjaRenderer.rerender_string_value itself) stops the same text
      # when it surfaces under an author-defined key or nested deeper.
      host_name = @vars["inventory_hostname"]?.try(&.as_s?) || @host.name
      # Only a file that reaches variables BY STRING needs the split scope:
      # every other template keeps every stored name (unread ones RAW), the
      # way issue #2049 left it.
      lazy = if names = prepared_names
               lazily_scoped?(names)
             else
               false
             end
      vars = {} of String => JSON::Any
      engine_vars = lazy ? ({} of String => JSON::Any) : vars
      unread_names = [] of String
      template_accesses = if template && prepared_names && !lazy
                            VariableSubstitutor::ExpressionReadPaths.template_node_read_accesses(template, @vars)
                          end
      @vars.each do |key, stored|
        if prepared_names && !prepared_names.includes?(key)
          # Unread by the AST: real never templates it for this file, so its
          # own text is kept verbatim - a lookup or an unresolvable name in
          # there must not run (issue #2049). A file that reaches names by
          # string leaves it out of the engine scope entirely and prepares
          # it on the read instead (issue #2945).
          vars[key] = stored
          unread_names << key if lazy
          next
        end
        prepared_values = prepared_scope_value(key, stored, substitutor, deferred_leaves, host_name, template_accesses)
        vars[key] = prepared_values
        engine_vars[key] = prepared_values unless lazy
      end

      metadata = PluginHelpers::TemplateMetadata.generate(metadata_src, template_path,
        include_ansible_managed: !@vars.has_key?("ansible_managed"),
        dest_path: metadata_dest)

      # Real ansible's template action copies task_vars untouched and only
      # adds generate_ansible_template_vars metadata, so ansible_host keeps
      # the origin host's inventory value even under delegate_to: (live-
      # verified vs 2.21.6: web1 ansible_host=127.0.0.1 delegated to helper
      # ansible_host=127.0.0.2 still renders 127.0.0.1). Only
      # inventory_hostname is pinned to the play's own host here.
      vars["inventory_hostname"] = JSON::Any.new(host_name)
      vars["template_host"] = JSON::Any.new(metadata.host)
      vars["template_path"] = JSON::Any.new(metadata.path)
      vars["template_fullpath"] = JSON::Any.new(metadata.fullpath)
      vars["template_uid"] = metadata.uid
      vars["template_destpath"] = metadata.destpath
      vars["template_run_date"] = template_metadata_datetime(metadata.run_date)
      if mtime = metadata.mtime
        vars["template_mtime"] = template_metadata_datetime(mtime)
      end
      if managed = metadata.ansible_managed
        vars["ansible_managed"] = JSON::Any.new(managed)
      end
      # Real's template action never injects the controller os.environ as
      # `environment`; @vars already carries the task's environment keyword
      # magic value (issue #3733).
      vars["vars"] = JSON::Any.new(vars.dup)
      return TemplateRenderScope.new(vars, vars) if unread_names.empty?
      {"inventory_hostname", "ansible_managed", "template_host",
       "template_path", "template_fullpath", "template_uid", "template_mtime",
       "template_run_date", "template_destpath"}.each do |key|
        if value = vars[key]?
          engine_vars[key] = value
        end
      end
      engine_vars["vars"] = JSON::Any.new(engine_vars.dup)

      prepare_lazily = ->(name : String) : JSON::Any do
        prepared_scope_value(name, @vars[name], substitutor, deferred_leaves, host_name, template_accesses)
      end
      resolver = DeferredTemplateVars.new do |name|
        if @vars.has_key?(name)
          engine_scope_value(prepare_lazily.call(name))
        end
      end
      # The whole-scope materialization prepares each name ONCE per call,
      # unlike the resolver (see DeferredTemplateVars).
      deferred_values = {} of String => JSON::Any
      whole_scope = -> {
        whole = vars.dup
        whole.delete("vars")
        unread_names.each do |name|
          whole[name] = deferred_values.fetch(name) do
            deferred_values[name] = prepare_lazily.call(name)
          end
        end
        whole["vars"] = JSON::Any.new(whole.dup)
        whole
      }
      TemplateRenderScope.new(vars, engine_vars, resolver, whole_scope)
    end

    # Python str() of the task's dest argument after Ansible's
    # ensure_type('dest', 'string'): a non-string YAML scalar (dest: true)
    # becomes "True", and an explicit null is no dest at all.
    private def template_metadata_dest : String?
      raw = @params["dest"]?
      return nil if raw.nil? || raw == Krikri::NONE_SENTINEL
      if native = Krikri.non_string_scalar(raw)
        Krikri.python_str_scalar(native)
      else
        raw
      end
    end

    # Real's generate_ansible_template_vars hands the template a naive local
    # datetime; the engine scope decodes this temporal wire marker back into
    # a JinjaDateTime::DateTime host object (Python str(datetime) text and
    # .year/.strftime methods), not a plain string.
    private def template_metadata_datetime(time : Time) : JSON::Any
      text = PluginHelpers::TemplateMetadata.format_datetime(time)
      iso = time.to_s("%Y-%m-%dT%H:%M:%S")
      microsecond = time.nanosecond // 1000
      iso += ".#{microsecond.to_s.rjust(6, '0')}" if microsecond != 0
      fields = [time.year, time.month, time.day, time.hour, time.minute] of Int32
      fields << time.second if time.second != 0 || microsecond != 0
      fields << microsecond if microsecond != 0
      repr = "datetime.datetime(#{fields.join(", ")})"
      JSON::Any.new(Krikri.datetime_wire_marker(iso, text, repr))
    end

    # Prepares one stored value for the engine scope: the hostvars magic per
    # host, an execution-resolved name verbatim, and every other value's
    # template levels re-rendered recursively. Shared by the eager walk (the
    # names this file's AST reads) and the deferred reads (the names it only
    # reaches by string), so both prepare a value the same way.
    private def prepared_scope_value(key : String, stored : JSON::Any, substitutor : VarSubstitutor,
                                     deferred_leaves : Hash(String, String), host_name : String,
                                     template_accesses : Hash(String, Array(Array(String))?)? = nil) : JSON::Any
      if key == "hostvars"
        # The hostvars magic is NOT one host's value: each entry must
        # re-render in ITS OWN host's scope (Ansible's HostVarsVars
        # templar). The generic re-render below would have rendered
        # every entry with THIS host's vars.
        # The re-renders are EAGER (every value, up front) while
        # ansible-core templates a variable's value lazily at its USE:
        # a `vars`-dict or top-level fact read inside a value this
        # template never touches prints no deprecation in real (live-
        # verified vs 2.21.6), so those reads are silenced here and
        # re-detected on the parsed template for the names it actually
        # reads (see #re_rendered_var_fact_origin /
        # #re_rendered_var_vars_origin).
        return VarSubstitutor.suppress_eager_scope_deprecations do
          VariableSubstitutor::JinjaRenderer.prepare_hostvars(stored, substitutor, defer_unresolved: true, deferred_leaves: deferred_leaves)
        end
      end
      value = stored
      unless VarSubstitutor.resolved_var_name?(host_name, key)
        begin
          value = VarSubstitutor.suppress_eager_scope_deprecations do
            access_paths = template_accesses.try(&.[key]?)
            if access_paths && (value.raw.is_a?(Hash) || value.raw.is_a?(Array))
              VariableSubstitutor::JinjaRenderer.rerender_container_paths(
                value, substitutor, access_paths, defer_unresolved: true,
                deferred_leaves: deferred_leaves, owner: key)
            else
              VariableSubstitutor::JinjaRenderer.rerender_nested_templates(value, substitutor, defer_unresolved: true, deferred_leaves: deferred_leaves)
            end
          end
        rescue Krikri::UndefinedVariableError
          # A role default that references an undefined variable stays raw;
          # only a template that actually uses it fails, like Ansible.
        rescue ex : Krikri::PythonLookupRunner::LookupError | Krikri::FirstFoundLookupError | Krikri::PipeLookupError
          # Real templates a variable's value only when the template
          # reads it, so a lookup this host cannot resolve is invisible
          # to a render that never touches the variable (kpg issue
          # #1531: a play-level `kpg_lookup_value: "{{ query('kpg_list') }}"`
          # beside an ordinary template). The leaf still loads into the
          # engine scope as a strict Undefined carrying the lookup's own
          # message (see #engine_scope_value), so a template that DOES
          # read it fails with real's wording instead of rendering the
          # raw expression.
          value = JSON::Any.new(UNDEFINED_LEAF_MARKER_OPEN + (ex.message || "lookup failed") + UNDEFINED_LEAF_MARKER_CLOSE)
        rescue ex : VariableSubstitutor::FilterEngine::UnknownFilterError
          # Same laziness for an unknown filter in a variable's value
          # (issue #1619: a play-level
          # `kpg_expr_value: "{{ 'x' | kpg_multi('a', 'b') }}"`
          # beside an ordinary template): real compiles the value only
          # when the template reads it, so an untouched var can never
          # fail the render. A read var still fails exactly as issue
          # #709 pins - the marker's "Syntax error in template: ..."
          # body becomes the strict Undefined's message in
          # #engine_scope_value, which drives the same crash shape and
          # var-definition Origin the eager path used to.
          if (msg = ex.message) && UnknownFilter.detail?(msg)
            value = JSON::Any.new(UNDEFINED_LEAF_MARKER_OPEN + TemplateSyntaxErrorText.wrap(msg) + UNDEFINED_LEAF_MARKER_CLOSE)
          else
            raise ex
          end
        end
      end
      # The scope value's own provenance: real tags every YAML-sourced
      # value with its defining node, and a filter that deprecates its
      # INPUT (from_yaml/from_yaml_all) prints that tag (see
      # VarSubstitutor#opaque_value_origin).
      VarSubstitutor.note_prepared_value(host_name, key, stored, value)
      value
    end

    # Method-call `.join(` form that Jinja2 permits but the engine's
    # parser rejects: `{{ "SEP".join(LIST) }}` is the standard `sep.join(list)`
    # idiom (dev-sec os_hardening's securetty template uses it). Rewritten
    # into the equivalent `LIST | join("SEP")` filter.
    # $1 = the sep string literal, $2 = the list expression being joined.
    # `[^"\\]` excludes `\n` too (not just cosmetic): a template
    # with an ODD number of `"` characters total has no valid second
    # quote to close a literal at all, so the unbounded `(?:[^"\\]|\\.)*`
    # tries every possible split of the REST OF THE FILE between its two
    # alternatives looking for one - mrlesmithjr.netdata's own 5934-line
    # netdata.conf.j2 has exactly one stray `"` in the whole file, and
    # this pattern alone was the one that actually overflowed PCRE2's
    # JIT match-time stack.
    # Real quoted string literals here are always single-line.
    JOIN_METHOD = /("(?:[^"\\\n]|\\.)*")\s*\.join\(\s*([^)\n]*?)\s*\)/

    # Method-call `.split(...)` - real Python's own str.split() method
    # (not a Jinja2 filter - Jinja2 exposes native object methods
    # directly), rejected by the engine's parser. dev-sec
    # apache_hardening's own httpd.conf.j2 uses it to pick the minor
    # version out of an already-parsed `apache_version` string:
    # `{% if apache_version.split('.')[1] == '4' %}`. Rewritten to
    # `VAR | split(ARGS)` (see jinja_filters.cr's own :split filter).
    # $1 = the dotted/bracketed variable expression being split
    # (`apache_version`, `_apache_version.stdout`, ...), $2 = the raw
    # argument text (possibly empty, for Python's own no-arg whitespace-
    # split form), $3 = an optional trailing literal numeric index
    # (`apache_version.split('.')[1]` - split()'s result is almost
    # always indexed immediately), re-emitted as an index on the
    # filtered list so `split('.')[2]` picks the third field instead
    # of capping splits at two (`split(sep, maxsplit)` means something
    # else).
    #
    # Group 1 alternates `.ident`/`[...]` suffixes in any order so the
    # match starts at the expression root: a dot-segments-only pattern
    # would fail to match `hostvars[host].wireguard_address.split('/')[0]`
    # from "hostvars" and instead rewrite from "wireguard_address",
    # leaving a syntactically invalid `hostvars[host].(...)` prefix
    # (githubixx.ansible_role_wireguard's wg.conf.j2).
    SPLIT_METHOD = /([A-Za-z_]\w*(?:\.[A-Za-z_]\w*|\[[^\]]*\])*)\.split\(([^)]*)\)(?:\[(\d+)\])?/

    # A `{% if EXPR %}`/`{% elif EXPR %}` statement tag - $1/$4 are the
    # optional whitespace-control markers, either the trim `-` or the
    # keep `+` (both preserved as-is on rewrite so the engine's native
    # whitespace-control handling still sees them), $2 the keyword, $3 the
    # condition - each is wrapped with `| pytruthy` below (see the comment
    # inside the gsub block) so a falsy-but-non-empty condition behaves
    # like real Jinja2. Deliberately does NOT match `{% for %}` - `for x
    # in list` is valid syntax on its own and must never be touched.
    TAG_IF_ELIF = /\{%(-|\+?)\s*(if|elif)\s+(.*?)\s*(-|\+?)%\}/

    # `{% for (key, value) in dict.items() %}` - the idiomatic Jinja2 way
    # to iterate a dict's key/value pairs (mysql_hardening's
    # hardening.cnf.j2 writes it exactly this way). Only the parens around
    # the loop variables are stripped; `.items()` itself is evaluated
    # natively by the engine and must stay (stripping it would break
    # `.items() | sort`, jtyr.nsswitch's nsswitch.conf.j2).
    FOR_TUPLE_PARENS = /(\{%-?\s*for\s+)\(([^)]+)\)(\s+in\s+)/

    # krikri-jinja's lexer assumes every tag opener is two characters wide
    # (`content_start = next_delim + 2`). Real Jinja2 accepts an explicit
    # empty opener (ansible's template.py keeps `args.get`'s "" instead of
    # falling back to the default): the empty opener matches at every
    # position, so the tag's expression starts exactly where it matched and
    # extends to the next end delimiter. Rewrite those tags to an equivalent
    # two-character sentinel opener so the engine lexes the same expression
    # text real does (live-verified against 2.21.6).
    private def remap_empty_start_delimiters(content : String,
                                             options : KrikriJinja::LexerOptions)
      starts = [
        {"comment_begin", options.comment_start},
        {"variable_begin", options.var_start},
        {"block_begin", options.block_start},
      ]
      empty_kind = starts.find { |pair| pair[1].empty? }
      return {content, options} unless empty_kind
      sentinel = empty_delimiter_sentinel(content, options)
      ends = {
        "comment_begin"  => options.comment_end,
        "variable_begin" => options.var_end,
        "block_begin"    => options.block_end,
      }
      ordered = starts.sort_by { |pair| {pair[1].size, pair[0]} }.reverse!
      io = String::Builder.new(content.size + 16)
      pos = 0
      while pos < content.size
        kind, opener = ordered.find! do |pair|
          candidate = pair[1]
          candidate.empty? || content[pos, candidate.size]? == candidate
        end
        empty = opener.empty?
        start = empty ? pos : pos + opener.size
        end_delim = ends[kind]
        close_idx, right_strip, plus_right =
          KrikriJinja::Lexer.scan_tag_end(content, start, end_delim, kind == "comment_begin")
        unless close_idx
          io << sentinel if empty
          io << content[pos..]
          break
        end
        core_end = close_idx + (right_strip ? 1 : 0) + end_delim.size
        if kind == "block_begin" && !opener.empty? &&
           raw_block_tag?(content, start, close_idx, plus_right)
          # Jinja's raw state consumes the body literally until `{% endraw %}`
          # without consulting the root alternation (live-verified vs 2.21.6:
          # an empty comment_start leaves `#}` inside a raw body alone).
          if raw_end = TemplateDoTagScanner.raw_block_end(content, core_end, options.block_start, options.block_end)
            io << content[pos...raw_end]
            pos = raw_end
            next
          end
        end
        io << sentinel if empty
        io << content[pos...core_end]
        after = core_end
        if right_strip
          if matched = content[after..]?.try(&.match(/\A\s+/))
            consumed = matched[0]
            io << consumed
            after += consumed.size
          end
        end
        if (kind == "block_begin" || kind == "comment_begin") && options.trim_blocks && !plus_right
          if content[after]? == '\n'
            io << '\n'
            after += 1
          elsif content[after, 2]? == "\r\n"
            io << "\r\n"
            after += 2
          end
        end
        pos = after
      end
      # An empty variable/block opener also matches at the end of the template:
      # Jinja emits a dangling opener there, so the variable one fails with
      # `unexpected 'end of template'` and the block one with `tag name
      # expected` (live-verified vs 2.21.6). An empty comment opener at EOF is
      # silently dropped instead.
      if pos >= content.size && (empty_kind[0] == "variable_begin" || empty_kind[0] == "block_begin")
        io << sentinel
      end
      new_options = KrikriJinja::LexerOptions.new(
        block_start: empty_kind[0] == "block_begin" ? sentinel : options.block_start,
        block_end: options.block_end,
        var_start: empty_kind[0] == "variable_begin" ? sentinel : options.var_start,
        var_end: options.var_end,
        comment_start: empty_kind[0] == "comment_begin" ? sentinel : options.comment_start,
        comment_end: options.comment_end,
        trim_blocks: options.trim_blocks,
        lstrip_blocks: options.lstrip_blocks,
        keep_trailing_newline: options.keep_trailing_newline,
        verbatim_expression_strings: options.verbatim_expression_strings
      )
      {io.to_s, new_options}
    end

    # Whether the block tag body is Jinja's `raw` opener, including its
    # leading/trailing whitespace-control markers.
    private def raw_block_tag?(content : String, start : Int32, close_idx : Int32,
                               plus_right : Bool) : Bool
      body = content[start...close_idx]
      body = body.rchop if plus_right && body.ends_with?('+')
      body = body.strip
      while body.starts_with?('-') || body.starts_with?('+')
        body = body[1..].strip
      end
      body == "raw"
    end

    # A two-character sentinel absent from the template and not colliding
    # with any configured delimiter.
    private def empty_delimiter_sentinel(content : String,
                                         options : KrikriJinja::LexerOptions) : String
      configured = [options.block_start, options.block_end, options.var_start, options.var_end,
                    options.comment_start, options.comment_end]
      code = 0xF000
      loop do
        candidate = String.build { |io| io << code.chr << (code + 1).chr }
        return candidate unless content.includes?(candidate) || configured.includes?(candidate)
        code += 2
        code = 0xF000 if code >= 0xF8FE
      end
    end

    # Reads one of the six Jinja delimiter-string task params, falling
    # back to Jinja2's own default only when the key is missing. Ansible
    # uses args.get(key, default), so an explicit empty string is kept and
    # really lexes with an empty delimiter (live-verified on 2.21.6: an
    # empty variable_start_string makes `{{ 'x' }}` fail with a syntax
    # error rather than falling back to `{{`).
    private def delimiter_param(name : String, default : String) : String
      raw = @params[name]?
      raw.nil? ? default : raw
    end

    # Whether Ansible's templating engine would compile *content* at all -
    # its is_possibly_template gate: a literal leading `#jinja2:` override
    # header, or one of the variable/block/comment START markers anywhere
    # in the text. Anything else is handed back untouched, so no Jinja
    # behavior (the newline_sequence normalization included) can apply to
    # it. The markers are the task's own delimiter params, not bare
    # Jinja2 defaults, because Ansible merges them into the same override
    # set the gate consults.
    private def template_engine_would_render?(content : String) : Bool
      return true if content.starts_with?(PluginHelpers::TemplateDirectives::PREFIX)
      [delimiter_param("variable_start_string", "{{"),
       delimiter_param("block_start_string", "{%"),
       delimiter_param("comment_start_string", "{#")].any? { |marker| content.includes?(marker) }
    end

    # Ansible's _find_needle search for a bare relative template src
    # on the controller: a standalone playbook task's `src: foo.j2` also
    # resolves against the PLAYBOOK's own directory and its templates/
    # subdir (which is how `template: src: bench-report.j2` finds
    # <playbook_dir>/templates/bench-report.j2 when the process CWD is
    # somewhere else entirely). Returns the resolved path, or nil when
    # every candidate is exhausted - the caller then fails the task with
    # Ansible's exact "Could not find or access" wording.
    # Ansible's path_dwim_relative_stack shape: an absolute (or ~)
    # src takes the absolute branch and builds NO candidate list, a
    # relative one is searched through the task's search stack
    # (ansible_search_path, minus the trailing basedir entry Ansible's job
    # var appends - the dwim lookup adds the basedir separately and
    # unconditionally) plus the playbook basedir. Returns {resolved path or
    # nil, candidate list}.
    private def resolve_controller_src(src : String) : {String?, Array(String)}
      if src.starts_with?('/') || src.starts_with?("~")
        lookup = Krikri::NeedleLookup.resolve([] of String, Dir.current, "templates", src)
        return {normalize_resolved_src(lookup.resolved), [] of String}
      end

      playbook_dir = @vars["playbook_dir"]?.try(&.as_s?)
      return {nil, [] of String} unless playbook_dir && !playbook_dir.empty?

      stack = raw_search_stack(playbook_dir)
      lookup = Krikri::NeedleLookup.resolve(stack, File.expand_path(playbook_dir), "templates", src)
      {normalize_resolved_src(lookup.resolved), lookup.candidates}
    end

    # Ansible's loader reads through path_dwim, whose unfrackpath normpaths
    # the resolved path and drops a trailing separator. An empty src dwims
    # to an existing directory (<basedir>/templates/ or <basedir>/), so the
    # read error names it without that slash.
    private def normalize_resolved_src(path : String?) : String?
      return nil unless path
      path == "/" ? path : path.rstrip('/')
    end

    # The raw dwim search stack reconstructed from ansible_search_path
    # (which the executor builds in Ansible's job-var shape: search stack
    # plus the basedir appended when not already present). The dwim
    # lookup itself must NOT see that appended basedir - it adds its own
    # unconditionally - so a trailing entry equal to the playbook dir is
    # dropped, but only when the stack has more than one entry (a plain
    # playbook task's single entry IS the task dir, which the basedir
    # append skipped as already-present).
    private def raw_search_stack(playbook_dir : String) : Array(String)
      paths = @vars["ansible_search_path"]?.try(&.as_a?).try do |entries|
        entries.compact_map do |entry|
          entry.as_s?
        end
      end
      return [playbook_dir] unless paths && !paths.empty?
      return paths[0...paths.size - 1] if paths.size > 1 && paths.last == playbook_dir
      paths
    end

    # Jinja's lexer normalizes raw line breaks inside string literals to
    # newline_sequence before unescaping, while escaped `\n` stays LF and
    # substituted variable values keep their own bytes (issue #3914).
    # Engine source is normalized to LF, so every raw literal break gets a
    # NEWLINE_MARK in front of it; the parsed ConstNode values then swap
    # the marked break for the real sequence. Marking after the existing
    # NEWLINE_MARK escape pass keeps user marker characters distinct.
    private def mark_literal_newlines(template : String, options : KrikriJinja::LexerOptions) : String
      raw_spans = TemplateDoTagScanner.raw_block_spans(
        template, options.block_start, options.block_end,
        options.var_start, options.var_end, options.comment_start, options.comment_end)
      String.build(template.bytesize) do |io|
        i = 0
        span_index = 0
        while i < template.size
          if span_index < raw_spans.size && i == raw_spans[span_index][0]
            stop = raw_spans[span_index][1]
            io << template[i...stop]
            i = stop
            span_index += 1
            next
          end
          opener = next_template_opener(template, i, options)
          unless opener
            io << template[i..]
            break
          end
          pos, kind = opener
          if span_index < raw_spans.size && pos == raw_spans[span_index][0]
            stop = raw_spans[span_index][1]
            io << template[i...stop]
            i = stop
            span_index += 1
            next
          end
          io << template[i...pos] if pos > i
          i = copy_template_span(io, template, pos, kind, options)
        end
      end
    end

    private def next_template_opener(template : String, from : Int32,
                                     options : KrikriJinja::LexerOptions) : {Int32, Symbol}?
      candidates = [] of {Int32, Symbol}
      if idx = template.index(options.var_start, from)
        candidates << {idx, :var}
      end
      if idx = template.index(options.block_start, from)
        candidates << {idx, :block}
      end
      if idx = template.index(options.comment_start, from)
        candidates << {idx, :comment}
      end
      candidates.min_by? { |(candidate_pos, _)| candidate_pos }
    end

    private def copy_template_span(io : String::Builder, template : String, pos : Int32,
                                   kind : Symbol, options : KrikriJinja::LexerOptions) : Int32
      opener, closer = case kind
                       when :var   then {options.var_start, options.var_end}
                       when :block then {options.block_start, options.block_end}
                       else             {options.comment_start, options.comment_end}
                       end
      content_start = pos + opener.size
      if kind == :comment
        close = template.index(closer, content_start)
        unless close
          io << template[pos..]
          return template.size
        end
        after = close + closer.size
        io << template[pos...after]
        return after
      end
      close = find_tag_close(template, content_start, closer)
      unless close
        io << template[pos..]
        return template.size
      end
      close_at, after = close
      io << template[pos...content_start]
      io << mark_tag_literal_newlines(template[content_start...close_at])
      io << template[close_at...after]
      after
    end

    private def find_tag_close(text : String, from : Int32, closer : String) : {Int32, Int32}?
      i = from
      quote : Char? = nil
      balance = closer.starts_with?('}')
      depth = 0
      while i < text.size
        char = text[i]
        if inner = quote
          if char == '\\'
            i += 2
            next
          end
          quote = nil if char == inner
        elsif char == '\'' || char == '"'
          quote = char
        elsif balance && char == '{'
          depth += 1
        elsif balance && char == '}' && depth > 0
          depth -= 1
        elsif text[i, closer.size] == closer
          return {i, i + closer.size}
        end
        i += 1
      end
      nil
    end

    private def mark_tag_literal_newlines(body : String) : String
      String.build(body.bytesize) do |io|
        i = 0
        quote : Char? = nil
        while i < body.size
          char = body[i]
          if inner = quote
            if char == '\\' && i + 1 < body.size
              following = body[i + 1]
              if following == '\r' || following == '\n'
                io << char
                i += 1
                next
              end
              io << char << following
              i += 2
              next
            end
            if char == inner
              quote = nil
              io << char
              i += 1
            elsif char == '\r'
              io << NEWLINE_MARK << char
              i += 1
              if body[i]? == '\n'
                io << '\n'
                i += 1
              end
            elsif char == '\n'
              io << NEWLINE_MARK << char
              i += 1
            else
              io << char
              i += 1
            end
          else
            quote = char if char == '\'' || char == '"'
            io << char
            i += 1
          end
        end
      end
    end

    private def normalize_literal_newlines(template : KrikriJinja::Nodes::TemplateNode,
                                           sequence : String) : Nil
      normalize_template_nodes(template.body, sequence)
    end

    private def normalize_template_nodes(nodes : Array(KrikriJinja::Nodes::Node), sequence : String) : Nil
      nodes.each { |node| normalize_template_node(node, sequence) }
    end

    private def normalize_template_node(node : KrikriJinja::Nodes::Node, sequence : String) : Nil
      case node
      when KrikriJinja::Nodes::TemplateNode
        normalize_template_nodes(node.body, sequence)
      when KrikriJinja::Nodes::OutputNode, KrikriJinja::Nodes::DoNode
        normalize_expr_node(node.expr, sequence)
      when KrikriJinja::Nodes::IfNode
        normalize_if_node(node, sequence)
      when KrikriJinja::Nodes::ForNode
        normalize_for_node(node, sequence)
      when KrikriJinja::Nodes::SetNode
        normalize_set_node(node, sequence)
      when KrikriJinja::Nodes::BlockNode, KrikriJinja::Nodes::SpacelessNode,
           KrikriJinja::Nodes::AutoescapeNode
        normalize_template_nodes(node.body, sequence)
      when KrikriJinja::Nodes::MacroNode
        normalize_macro_node(node, sequence)
      when KrikriJinja::Nodes::CallNode
        normalize_call_node(node, sequence)
      when KrikriJinja::Nodes::FilterBlockNode
        normalize_expr_node(node.filter, sequence)
        normalize_template_nodes(node.body, sequence)
      when KrikriJinja::Nodes::WithNode
        normalize_bindings(node.bindings, sequence)
        normalize_template_nodes(node.body, sequence)
      when KrikriJinja::Nodes::IncludeNode, KrikriJinja::Nodes::ExtendsNode,
           KrikriJinja::Nodes::ImportNode
        normalize_expr_node(node.template, sequence)
      when KrikriJinja::Nodes::PrintNode
        normalize_expr_list(node.exprs, sequence)
      when KrikriJinja::Nodes::TransNode
        normalize_trans_node(node, sequence)
      end
    end

    private def normalize_if_node(node : KrikriJinja::Nodes::IfNode, sequence : String) : Nil
      node.branches.each do |(test, body)|
        normalize_expr_node(test, sequence)
        normalize_template_nodes(body, sequence)
      end
      if orelse = node.orelse
        normalize_template_nodes(orelse, sequence)
      end
    end

    private def normalize_for_node(node : KrikriJinja::Nodes::ForNode, sequence : String) : Nil
      normalize_expr_node(node.iter, sequence)
      if test = node.test
        normalize_expr_node(test, sequence)
      end
      normalize_template_nodes(node.body, sequence)
      if orelse = node.orelse
        normalize_template_nodes(orelse, sequence)
      end
    end

    private def normalize_set_node(node : KrikriJinja::Nodes::SetNode, sequence : String) : Nil
      normalize_expr_node(node.expr, sequence)
      if target = node.attr_target
        normalize_expr_node(target, sequence)
      end
      normalize_named_exprs(node.filter_kwargs, sequence)
      normalize_expr_list(node.filter_args, sequence)
      if body = node.body
        normalize_template_nodes(body, sequence)
      end
    end

    private def normalize_macro_node(node : KrikriJinja::Nodes::MacroNode, sequence : String) : Nil
      normalize_optional_exprs(node.params.map { |(_, default)| default }, sequence)
      normalize_template_nodes(node.body, sequence)
    end

    private def normalize_call_node(node : KrikriJinja::Nodes::CallNode, sequence : String) : Nil
      normalize_expr_node(node.macro_expr, sequence)
      normalize_expr_list(node.args, sequence)
      normalize_named_exprs(node.kwargs, sequence)
      normalize_optional_exprs(node.call_params.map { |(_, default)| default }, sequence)
      if body = node.body
        normalize_template_nodes(body, sequence)
      end
    end

    private def normalize_trans_node(node : KrikriJinja::Nodes::TransNode, sequence : String) : Nil
      if context = node.context
        normalize_expr_node(context, sequence)
      end
      normalize_named_exprs(node.args, sequence)
      normalize_template_nodes(node.body, sequence)
      if plural = node.plural
        normalize_template_nodes(plural, sequence)
      end
    end

    private def normalize_bindings(bindings : Array(Tuple(String, KrikriJinja::Nodes::ExprNode)),
                                   sequence : String) : Nil
      bindings.each { |(_, value)| normalize_expr_node(value, sequence) }
    end

    private def normalize_named_exprs(pairs : Array(Tuple(String, KrikriJinja::Nodes::ExprNode)),
                                      sequence : String) : Nil
      pairs.each { |(_, value)| normalize_expr_node(value, sequence) }
    end

    private def normalize_optional_exprs(exprs : Array(KrikriJinja::Nodes::ExprNode?),
                                         sequence : String) : Nil
      exprs.each do |expr|
        normalize_expr_node(expr, sequence) if expr
      end
    end

    private def normalize_expr_list(exprs : Array(KrikriJinja::Nodes::ExprNode), sequence : String) : Nil
      exprs.each { |expr| normalize_expr_node(expr, sequence) }
    end

    private def normalize_expr_node(expr : KrikriJinja::Nodes::ExprNode, sequence : String) : Nil
      case expr
      when KrikriJinja::Nodes::ConstNode
        value = expr.value
        if value.is_a?(String) && value.includes?(NEWLINE_MARK)
          expr.value = value.gsub("#{NEWLINE_MARK}\n", sequence)
        end
      when KrikriJinja::Nodes::NameNode, KrikriJinja::Nodes::InTestNode
        nil
      when KrikriJinja::Nodes::ListExprNode, KrikriJinja::Nodes::TupleExprNode
        normalize_expr_list(expr.items, sequence)
      when KrikriJinja::Nodes::DictExprNode
        normalize_expr_list(expr.keys, sequence)
        normalize_expr_list(expr.values, sequence)
      when KrikriJinja::Nodes::BinOpNode
        normalize_expr_node(expr.left, sequence)
        normalize_expr_node(expr.right, sequence)
      when KrikriJinja::Nodes::UnaryOpNode
        normalize_expr_node(expr.operand, sequence)
      when KrikriJinja::Nodes::CompareNode
        normalize_expr_node(expr.left, sequence)
        normalize_expr_list(expr.comparators, sequence)
      when KrikriJinja::Nodes::ConcatNode
        normalize_expr_list(expr.parts, sequence)
      when KrikriJinja::Nodes::GetattrNode
        normalize_expr_node(expr.obj, sequence)
      else
        normalize_compound_expr_node(expr, sequence)
      end
    end

    private def normalize_compound_expr_node(expr : KrikriJinja::Nodes::ExprNode, sequence : String) : Nil
      case expr
      when KrikriJinja::Nodes::FilterNode, KrikriJinja::Nodes::TestNode
        normalize_expr_node(expr.target, sequence)
        normalize_expr_list(expr.args, sequence)
        normalize_named_exprs(expr.kwargs, sequence)
      when KrikriJinja::Nodes::GetitemNode
        normalize_expr_node(expr.obj, sequence)
        normalize_expr_node(expr.key, sequence)
      when KrikriJinja::Nodes::SliceNode
        normalize_expr_node(expr.obj, sequence)
        normalize_optional_exprs([expr.start, expr.stop, expr.step], sequence)
      when KrikriJinja::Nodes::CallExprNode
        normalize_expr_node(expr.func, sequence)
        normalize_expr_list(expr.args, sequence)
        normalize_named_exprs(expr.kwargs, sequence)
      when KrikriJinja::Nodes::CondExprNode
        normalize_expr_node(expr.test, sequence)
        normalize_expr_node(expr.truthy, sequence)
        if falsy = expr.falsy
          normalize_expr_node(falsy, sequence)
        end
      end
    end

    # True when any of the six Jinja delimiter strings differs from Jinja's
    # default. The text-level Jinja compat rewrites (#rewrite_jinja_compat's
    # JOIN_METHOD/SPLIT_METHOD/TAG_IF_ELIF/FOR_TUPLE_PARENS regexes) hard-code
    # the classic delimiter shapes; with custom delimiters those byte
    # sequences are literal template text, and rewriting them would
    # corrupt the output - so the whole rewrite pass is skipped for such
    # templates.
    private def custom_delimiters?(options : KrikriJinja::LexerOptions) : Bool
      options.block_start != "{%" || options.block_end != "%}" ||
        options.var_start != "{{" || options.var_end != "}}" ||
        options.comment_start != "{#" || options.comment_end != "#}"
    end

    # Text-level Jinja compat rewrites applied before parsing: `.join(` /
    # `.split(...)` method calls, `{% if %}`/`{% elif %}` conditions
    # (wrapped with `| pytruthy`), and parenthesized `for` targets. Inline
    # ternaries (`{{ A if C else B }}`) are deliberately NOT rewritten
    # here: the engine parses and evaluates them natively, and LAZILY - an
    # eager filter rewrite would evaluate the untaken branch
    # (rolehippie.prometheus's default.j2: `' --storage.tsdb.retention.
    # size=' + prometheus_tsdb_retention_size if ... | default(false)
    # else ''`, with the var defaulting to null, failed with "unsupported
    # operands for +: String and Nil" where real Jinja2 never evaluates it).
    REWRITE_MAX_PASSES = 20

    private def rewrite_jinja_compat(template : String) : String
      # A `{% raw %}` body is literal text - the text-level rewrites below
      # must never touch it. Without this, the TAG_IF_ELIF rewrite turned
      # a raw body's `{% if y %}` into `{% if (y) | pytruthy %}`, so a
      # template rendered through the template module emitted rewritten
      # source where ansible emitted the raw bytes verbatim (WS-021).
      return rewrite_jinja_compat_text(template) unless template.includes?("raw")
      spans = TemplateDoTagScanner.raw_block_spans(template)
      return rewrite_jinja_compat_text(template) if spans.empty?
      String.build do |io|
        cursor = 0
        spans.each do |(start, stop)|
          io << rewrite_jinja_compat_text(template[cursor...start])
          io << template[start...stop]
          cursor = stop
        end
        io << rewrite_jinja_compat_text(template[cursor..])
      end
    end

    private def rewrite_jinja_compat_text(template : String) : String
      # Bounded defense-in-depth against a non-converging rewrite pass: a
      # hard cap turns any future idempotence bug into a merely-imperfect
      # render instead of a permanent hang (same bounded-retemplating
      # pattern VarSubstitutor#substitute uses for its own loop).
      REWRITE_MAX_PASSES.times do
        once = template
        # Rewrite `.join(` method calls to the join filter.
        once = once.gsub(JOIN_METHOD) do
          "#{$2} | join(#{$1})"
        end
        # Then rewrite `.split(...)` method calls to the split filter.
        once = once.gsub(SPLIT_METHOD) do
          rewritten = $2.strip.empty? ? "(#{$1} | split())" : "(#{$1} | split(#{$2}))"
          rewritten += "[#{$3}]" if $3?
          rewritten
        end
        # Then wrap every `{% if %}`/`{% elif %}` condition with
        # `| pytruthy` (see the comment inside the block below).
        once = once.gsub(TAG_IF_ELIF) do
          condition = $3
          # Already wrapped by an earlier pass through this same loop -
          # leave it exactly as-is instead of nesting another `| pytruthy`
          # around it every iteration, which would never converge (`once`
          # would keep differing from `template` forever).
          if condition.ends_with?("| pytruthy")
            "{%#{$1} #{$2} #{condition} #{$4}%}"
          else
            # `| pytruthy` (see jinja_filters.cr) fixes real Python/
            # Jinja2 truthiness for the *whole* condition (an empty string
            # or empty collection is false in Python/Jinja2; ssh_hardening
            # and os_hardening default several vars to `""` to mean
            # "unset" and gate config lines on them). Applied unconditionally
            # to every if/elif tag.
            "{%#{$1} #{$2} (#{condition}) | pytruthy #{$4}%}"
          end
        end
        # `{% for (k, v) in dict.items() %}` -> `{% for k, v in dict.items() %}`
        # (see FOR_TUPLE_PARENS above - `.items()` itself is evaluated
        # natively by the engine, left untouched).
        once = once.gsub(FOR_TUPLE_PARENS) { "#{$1}#{$2}#{$3}" }
        break if once == template
        template = once
      end
      template
    end

    # Ansible's boolean(value, strict=False): every BOOLEANS_TRUE spelling
    # (whitespace-stripped, case-insensitive y/yes/on/1/true/t) plus native
    # true/1/1.0; anything else - including explicit null - is false, while
    # an absent value takes *default*.
    private def jinja_bool_param(value : String?, default : Bool) : Bool
      return default if value.nil?
      Krikri.lenient_boolean_true?(value)
    end
  end
end
