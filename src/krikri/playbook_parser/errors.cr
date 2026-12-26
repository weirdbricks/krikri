require "../playbook_parser"

module Krikri
  ERROR_PREFIX = "[ERROR]: "

  # Shared base for exceptions whose raise site built a full stderr block:
  # the message is the block's first line without ERROR_PREFIX unless the
  # subclass supplies one explicitly.
  abstract class RenderedError < Exception
    include TypedRefusal
    getter render : String
    getter exit_code : Int32

    def initialize(@render : String, message : String? = nil, *,
                   fallback : String? = nil, @exit_code : Int32 = 4)
      super(message || render.lines.first?.try(&.lchop(ERROR_PREFIX)) || fallback || render)
    end
  end

  # Shared base for exceptions carrying an optional pre-built stderr block.
  # Every subclass carries the exit code its load refusal uses (4, ansible's
  # parser-error code, unless overridden - the rc=1 refusals below), so
  # krikri-playbook.cr needs no per-class rescue arm for them (issue #3479).
  abstract class OptionalRenderError < Exception
    include TypedRefusal
    property render : String?
    getter exit_code : Int32

    def initialize(message : String, @render : String? = nil, *, @exit_code : Int32 = 4)
      super(message)
    end

    # Prints this refusal the way the parse-time ladder's shared arm does:
    # the pre-built block, or a bare [ERROR] line when the raise site had
    # no source position. Subclasses whose no-render shape differs
    # override this (issue #3479).
    def print_refusal : Nil
      if render
        STDERR.print render
      else
        STDERR.puts "[ERROR]: #{message}".colorize(:red)
      end
    end
  end

  # A YAML syntax error in a playbook, carrying enough structure to be
  # rendered the way ansible-playbook renders one (see #render).
  class YamlSyntaxError < Exception
    include TypedRefusal
    getter path : String
    getter line : Int32
    getter column : Int32
    getter detail : String
    @colon_column : Int32?
    @colon_column_computed = false

    # libyaml's own wording for the single most common playbook YAML
    # mistake (an unquoted value containing ": "), kept as the fallback
    # for when ansible's colon heuristic (below) does not fire on the
    # offending line.
    COLON_DETAIL  = "mapping values are not allowed in this context"
    COLON_MESSAGE = "Colons in unquoted values must be followed by a non-space character."
    TAB_DETAIL    = "found a tab character"
    TAB_MESSAGE   = "Tabs are usually invalid in YAML."
    # ansible-core's loader refuses a collection used as a mapping key
    # with its own wording (not libyaml's - libyaml parses `key: {{ x }}`
    # happily as a flow-mapping key); verified against 2.19: rc=4, this
    # exact message, and the same worked-example block the colon error
    # appends, with a template-shaped example instead.
    QUOTING_MESSAGE = "This may be an issue with missing quotes around a template block."
    TRUNCATED_NOTE  = "(source not shown: file truncated)"

    # ansible-core's error layer re-scans the offending source line with one regex
    # heuristic for EVERY libyaml error (blanking single-line quoted values,
    # re-pointing colons): message and column come from it, not libyaml (#816).
    VALUE_LINE_RE     = /\A\s*(?:-\s+)*(?:[\w\s\[\]{}]+:\s+)?(?<value>.*)\z/
    QUOTED_VALUE_RE   = /\A\s*('[^']*'|"[^"]*")\s*\z/
    UNQUOTED_COLON_RE = /:(\z| )/

    # Reorders Crystal's YAML exception (context last) to Ansible's shape - context
    # first, capitalized, full-stopped (verified vs 2.19.4).
    def self.normalize(message : String) : String
      if match = message.match(/\A(.+?) at line \d+, column \d+, (while .+)\z/)
        problem = match[1]
        # libyaml appends a position to the context half as well
        # ("while parsing a flow sequence at line 2, column 10") -
        # Ansible shows the context without it.
        context = match[2].sub(/ at line \d+, column \d+\z/, "")
        "#{capitalize_first(context)} #{problem}."
      else
        stripped = message.sub(/ at line \d+, column \d+\z/, "")
        # Ansible upper-cases the first byte of the joined message and
        # leaves the rest alone (String#capitalize would lower-case it),
        # so libyaml's context-less problems ("did not find expected
        # <document start>") read capitalized too.
        capitalized = capitalize_first(stripped)
        capitalized.ends_with?(".") ? capitalized : "#{capitalized}."
      end
    end

    def self.capitalize_first(text : String) : String
      text.empty? ? text : "#{text[0].upcase}#{text[1..]}"
    end

    private def invalid_yaml_message : String
      "Invalid YAML in #{@path}: #{@detail} at line #{@line}, column #{@column}"
    end

    def initialize(@path : String, @content : String, cause : YAML::ParseException)
      @line = cause.line_number.to_i
      @column = cause.column_number.to_i
      @detail = self.class.normalize(cause.message || "invalid YAML")
      super(invalid_yaml_message)
    end

    # The quoting refusal has no libyaml cause at all: the file parses
    # fine here (and the position comes from the source map's
    # collection-as-key detection, not from a parse exception), so the
    # detail is Ansible's own message verbatim - no normalize.
    def initialize(@path : String, @content : String, line : Int32, column : Int32, @detail : String)
      @line = line
      @column = column
      super(invalid_yaml_message)
    end

    # Ansible echoes a tab in the offending source line as a single
    # space (verified by byte-diffing its output for a tab-indented file).
    private def echo(line : String) : String
      line.chomp.gsub('\t', ' ')
    end

    # The column ansible's colon heuristic reports for this error's own
    # source line, or nil when the heuristic does not fire (line past
    # EOF, a line holding only whitespace and a colon, a fully quoted
    # single-line value, or no space-or-EOL colon left once quoting is
    # accounted for).
    private def unquoted_colon_column : Int32?
      unless @colon_column_computed
        @colon_column_computed = true
        @colon_column = unquoted_colon_column_compute
      end
      @colon_column
    end

    private def unquoted_colon_column_compute : Int32?
      target_line = @content.lines[@line - 1]?
      return nil unless target_line
      return nil if target_line.lstrip.starts_with?(':')
      value_match = target_line.match(VALUE_LINE_RE)
      return nil unless value_match
      value = value_match["value"]
      fragment = value.match(QUOTED_VALUE_RE).try { |quoted| "." * quoted[0].size } || value
      return nil if fragment.empty?
      colon = fragment.match(UNQUOTED_COLON_RE)
      return nil unless colon
      value_match.begin(1) + colon.begin(0) + 1
    end

    def colon_error? : Bool
      !!unquoted_colon_column
    end

    private def bare_colon_error? : Bool
      detail.downcase.includes?(COLON_DETAIL) && !colon_error?
    end

    def tab_error? : Bool
      detail.downcase.includes?(TAB_DETAIL)
    end

    def quoting_error? : Bool
      detail == QUOTING_MESSAGE
    end

    # The text ansible's error layer builds for this failure (after its
    # heuristics over the offending source line), i.e. what follows
    # "YAML parsing failed: " in its output. Public because it is also the
    # str() of the parser error a per-task YAML load raises: an
    # include_vars load failure reports "message": "YAML parsing failed:
    # Tabs are usually invalid in YAML." - the heuristic text, never the
    # file path or libyaml's position.
    def ansible_message : String
      return COLON_MESSAGE if unquoted_colon_column
      return TAB_MESSAGE if tab_error?
      return QUOTING_MESSAGE if quoting_error?
      return self.class.capitalize_first(detail) if bare_colon_error?
      detail
    end

    # ansible-playbook's own layout, verified against ansible-core
    # 2.19.4:
    #
    #     [ERROR]: YAML parsing failed: <message>
    #     Origin: /abs/path.yml:1:9
    #
    #     1 this: is: bad: [
    #               ^ column 9
    #
    def render : String
      colon_column = unquoted_colon_column
      message = ansible_message
      # The heuristic re-points the Origin (and caret) at the colon it
      # found; every other error keeps libyaml's own position.
      column = colon_column || @column

      lines = @content.lines

      String.build do |io|
        io << ERROR_PREFIX << "YAML parsing failed: " << message << "\n"
        io << "Origin: " << File.expand_path(@path) << ":" << @line << ":" << column << "\n"
        io << "\n"

        if @line > lines.size
          # Ansible's wording when the reported position is past the
          # end of the file (an unterminated flow sequence reports the
          # line AFTER the last one).
          io << TRUNCATED_NOTE << "\n"
        else
          # Up to two lines of leading context, when there is one -
          # Ansible's SourceContext shows the two lines before the
          # offending one.
          gutter = @line.to_s.size
          if @line > 2
            ((Math.max(1, @line - 2))..(@line - 1)).each do |ctx|
              ctx_line = echo(lines[ctx - 1])
              io << ctx.to_s.rjust(gutter)
              io << " " << ctx_line unless ctx_line.empty?
              io << "\n"
            end
          elsif @line > 1 && (previous = lines[@line - 2]?)
            io << (@line - 1).to_s.rjust(gutter) << " " << echo(previous) << "\n"
          end

          prefix = "#{@line} ".rjust(gutter + 1)
          io << prefix << echo(lines[@line - 1]) << "\n"
          io << " " * (prefix.size + column - 1) << "^ column " << column << "\n"
        end

        # The quoting refusal reuses the colon error's whole worked-example
        # layout (same blank lines, same Should be: structure) with a
        # template-shaped example instead.
        example, fixed =
          if colon_column
            {"    raw: echo 'name: ansible'", "    raw: \"echo 'name: ansible'\""}
          elsif quoting_error?
            {"    raw: {{ some_var }}", "    raw: \"{{ some_var }}\""}
          else
            {nil, nil}
          end

        unless colon_column || quoting_error?
          # Ansible closes the block with a blank line. The colon
          # case below has its own trailing newline after the hint.
          io << "\n"
        end

        if example && fixed
          io << "\n\n"
          io << "For example:\n"
          io << "\n"
          io << example << "\n"
          io << "\n"
          io << "Should be:\n"
          io << "\n"
          io << fixed << "\n"
          # ansible-playbook emits one further blank line after the
          # hint block - verified by byte-diffing its output.
          io << "\n"
        end
      end
    end
  end

  # An unknown `strategy:`. Ansible reports it and exits 1, not the
  # parser-error 4 it uses for a malformed playbook. Real wraps it in an
  # Origin block at the play mapping (live-verified vs 2.21.6), so it
  # carries its pre-built render like its sibling OptionalRenderErrors
  # (issue #3484).
  class InvalidStrategyError < OptionalRenderError
    def exit_code : Int32
      1
    end
  end

  # A third-party strategy plugin that Ansible's loader would find but
  # this engine cannot execute (see PlaybookParser.strategy_plugin_source):
  # Python control-plane code driving Ansible's own iterator. Running the
  # play as linear instead changes its results whenever the plugin does
  # anything - a retry plugin turns a first-attempt failure into a
  # passing third attempt (issue #1657) - so the run stops at startup
  # rather than printing a warning nobody can act on. The message names
  # the retry fallback, whose env setting is the only opt-in to the
  # linear run.
  class UnexecutableStrategyPluginError < Exception
    include TypedRefusal

    def initialize(name : String, source : String)
      super("Strategy plugin '#{name}' (#{source}) cannot be executed by krikri-playbook; " \
            "set #{StrategyRetryFallback::RETRIES_ENV}=<n> to run this play as linear with each failed task retried <n> times, " \
            "or move the plugin's retries onto the tasks and use `strategy: linear`.")
    end
  end

  # A non-string free-form value on a meta: task (`meta: 5`, `meta: 3.5`,
  # `meta: [a]`). Ansible refuses it at playbook-load time with
  # mod_args.py's own AnsibleParserError - "[ERROR]: unexpected parameter
  # type in action: <class ...>", rc=4, with the task's Origin block
  # (live-verified vs 2.19.11). Strings, mappings and nulls parse fine
  # there and fail later, at strategy time (see TaskExecutor#execute_meta).
  class MetaActionTypeError < RenderedError
    def initialize(render : String)
      super(render, fallback: "unexpected parameter type in action")
    end
  end

  # Raised for constructs ansible-core rejects at PARSE time. Bypasses the
  # graceful per-task/per-play rescues (correct only for our own unsupported-X)
  # and propagates to "Error parsing playbook:" rc=1 - as real refuses the
  # removed `include:` (robertdebock.awx, round 162) before anything runs.
  class RemovedActionError < OptionalRenderError
    def exit_code : Int32
      1
    end
  end

  # A pre-2.0 legacy top-level task attribute (`sudo`/`su`/`always_run`/
  # etc.) sitting alongside a real module key. ansible-core's
  # ModuleArgsParser refuses to even start the run with "[ERROR]:
  # conflicting action statements: <module>, <legacy_key>" - a genuine
  # PARSER error (rc=4), NOT the removed-action-plugin rc=1
  # RemovedActionError models (verified against ansible-core 2.19.4:
  # jdauphant.ssh-config's own `shell: ... always_run: true` task exits 4).
  class ConflictingActionStatementsError < OptionalRenderError
  end

  # A playbook document that is not a list of plays (a bare string, a
  # mapping). Ansible refuses it at playbook-load time with
  # "[ERROR]: A playbook must be a list of plays, got a <class '...'>
  # instead: <path>" plus the document's 1:1 Origin block, rc=4
  # (live-verified vs 2.19.11). Carries the fully rendered stderr block
  # for krikri-playbook.cr to print verbatim.
  class PlaybookNotListError < OptionalRenderError
    def initialize(message : String, render : String)
      super(message, render)
    end
  end

  # A playbook a static `import_playbook:` names but the loader cannot
  # find. real's DataLoader raises AnsibleFileNotFound, which the parser
  # turns into the whole-run refusal "[ERROR]: Unable to retrieve file
  # contents. ...", on STDERR with NO Origin block and the generic-error
  # rc=1 (live-verified vs 2.21.6). The render is that release's single
  # collapsed line, cause and remote_src hint included.
  class ImportedPlaybookFileNotFoundError < Exception
    include TypedRefusal
    getter render : String

    def initialize(path : String)
      expanded = File.expand_path(path)
      message = "Unable to retrieve file contents. #{NeedleLookup.not_found_clause(expanded, [] of String)}: " \
                "[Errno 2] No such file or directory: '#{expanded}' " \
                "If you are using a module and expect the file to exist on the remote, see the remote_src option."
      super(message)
      @render = "#{ERROR_PREFIX}#{message}\n"
    end
  end

  # Shared base for a path the loader found but could not read as a file.
  class UnreadableFileError < RenderedError
    def initialize(path : String, error : IO::Error, *,
                   unknown_fallback : String = "Unknown error",
                   path_after_unknown : Bool = true)
      detail = io_error_detail(error, path, unknown_fallback, path_after_unknown)
      message = "An error occurred while trying to read the file '#{path}': #{detail}"
      super("#{ERROR_PREFIX}#{message}\n", message)
    end

    private def io_error_detail(error : IO::Error, path : String,
                                unknown_fallback : String, path_after_unknown : Bool) : String
      if errno = error.os_error
        "[Errno #{errno.value}] #{errno.message || "Unknown error"}: '#{path}'"
      elsif path_after_unknown
        "#{error.message || unknown_fallback}: '#{path}'"
      else
        error.message || unknown_fallback
      end
    end
  end

  # A playbook path that exists but cannot be read as a file - a directory
  # is the reachable case. real's DataLoader raises AnsibleParserError,
  # "An error occurred while trying to read the file '<path>': [Errno N]
  # <strerror>: '<path>'", on STDERR with no Origin and parser-error rc=4
  # (live-verified vs 2.21.6).
  class ImportedPlaybookUnreadableError < UnreadableFileError
    def initialize(path : String, error : IO::Error)
      super(File.expand_path(path), error,
        unknown_fallback: "unknown error", path_after_unknown: false)
    end
  end

  # A playbook document that loads as None (empty or comment-only). real's
  # Playbook._load_playbook_data refuses it with "Empty playbook, nothing
  # to do: <path>" on STDERR, no Origin block, parser-error rc=4
  # (live-verified vs 2.21.6). This applies to the top-level playbook and
  # to one reached through import_playbook: alike.
  class EmptyPlaybookError < Exception
    include TypedRefusal
    getter render : String

    def initialize(path : String)
      path = File.expand_path(path)
      message = "Empty playbook, nothing to do: #{path}"
      super(message)
      @render = "#{ERROR_PREFIX}#{message}\n"
    end
  end

  # PlaybookInclude load refusals for an import_playbook: entry (all live-verified
  # vs 2.21.6): conflicting spellings rc=1; bad key/null/non-string/undefined
  # var rc=4 with the Origins noted at each raise site. Carries the rendered block.
  class ImportPlaybookEntryError < Exception
    include TypedRefusal
    getter render : String
    getter exit_code : Int32

    def initialize(message : String, @render : String, @exit_code : Int32 = 4)
      super(message)
    end
  end

  # A playbook that imports itself, directly or through a chain. Real has
  # no cycle guard: it recurses until CPython's recursion limit trips, then
  # the run dies with "[ERROR]: Unexpected Exception, this is probably a
  # bug: maximum recursion depth exceeded" plus a ~2600-line traceback and
  # rc=250 (live-verified vs 2.21.6). The traceback is Python frames of the
  # release and its interpreter, so this reproduces the visible [ERROR]
  # line and the exit code, not the frames; the plain regression test
  # (test/integration/import_playbook_recursion_test.cr) pins both.
  class ImportPlaybookRecursionError < Exception
    include TypedRefusal
    getter render : String
    getter exit_code : Int32

    def initialize
      message = "Unexpected Exception, this is probably a bug: maximum recursion depth exceeded"
      super(message)
      @render = "#{ERROR_PREFIX}#{message}\n"
      @exit_code = 250
    end
  end

  # `static:` beside a NON-include action: ModuleArgsParser resolves it as a
  # TaskInclude-only attribute, so nothing conflicts - real refuses it as an
  # invalid Task attribute rc=4 (live-verified vs 2.19.11), Origin at static:.
  class InvalidTaskAttributeError < RenderedError
    def initialize(message : String, render : String)
      super(render, message)
    end
  end

  # A task/play keyword VALUE real's load-time validation refuses by TYPE
  # (issue #2922). Two distinct shapes, both aborting before any play
  # banner:
  #  * Base.validate's isa='string' check ("The field 'name' is supposed
  #    to be a string type ...") is an AnsibleParserError - rc=4;
  #  * Base._load_tags' "tags must be specified as a list" is a plain
  #    AnsibleError - rc=1 (live-verified vs 2.21.6).
  # The render was built at the raise site, where the source map lives.
  class KeywordValueTypeError < RenderedError
    def initialize(render : String, exit_code : Int32 = 4)
      super(render, fallback: "invalid keyword value", exit_code: exit_code)
    end
  end

  # mod_args.parse's reserved-namespace refusal: a user task arg starting
  # `_ansible_` (other than a free-form action's) aborts the playbook load
  # with this bare [ERROR] line and rc=1 before any play banner.
  class InvalidReservedParamError < RenderedError
    def initialize(render : String, exit_code : Int32 = 1)
      super(render, fallback: "invalid reserved parameter", exit_code: exit_code)
    end
  end

  # A play-level key ansible-core's Play.FieldAttributes does not declare -
  # Base._validate_attributes refuses the whole playbook at load time
  # with "'<key>' is not a valid attribute for a Play", rc=4, the Origin
  # at the key (live-verified vs 2.21.6, issue #2694 for `become_pass:`).
  # Carries the rendered stderr block for krikri-playbook.cr to print
  # verbatim.
  class InvalidPlayAttributeError < OptionalRenderError
  end

  # A play with no `hosts:` key. Ansible's Play.post_validate refuses it as
  # a required field - "[ERROR]: The field 'hosts' is required but was not
  # set." with the play mapping's own Origin, parser-error rc=4 - and the
  # load of a playbook containing it never reaches execution, however
  # deeply the play is nested (a top-level play and one an import_playbook:
  # brings in alike, live-verified vs 2.21.6, issue #2781). Carries the
  # rendered stderr block for WholeRunLoadRefusal to print verbatim.
  class PlayHostsRequiredError < OptionalRenderError
  end

  # Bad include/include-role directive arguments, rejected at LOAD (rc=4, before
  # any banner): wrong value types, unknown options, missing name:/file:,
  # bad apply:. Per-shape wording is at the raise sites; this class carries the
  # rendered stderr block (Origin only when the raise carries obj=data).
  class IncludeDirectiveError < RenderedError
    def initialize(render : String)
      super(render, fallback: "invalid include directive arguments")
    end
  end

  # Task.preprocess_data's loop rewrite refusals (duplicate loop /
  # valueless with_*) - AnsibleError rc=1 with the task's Origin, NOT
  # the parser-error 4 the directive refusals above carry.
  class LoopPreprocessError < RenderedError
    def initialize(render : String)
      super(render, fallback: "invalid loop", exit_code: 1)
    end
  end

  # RoleDefinition._load_role_name's refusal for a role definition mapping
  # (a dict-form include_role:/import_role: name, or a `roles:` entry /
  # meta/main.yml dependency mapping) with no usable role:/name: value - an
  # AnsibleError (rc=1, no play banner), not the parser-error 4 of the
  # scalar "Invalid role definition".
  class DictRoleDefinitionError < RenderedError
    def initialize(render : String)
      super(render, fallback: "role definitions must contain a role name", exit_code: 1)
    end
  end

  # RoleInclude.load's refusal for a `roles:` entry (play-level, or a role's
  # own meta/main.yml `dependencies:` list) that is neither a string nor a
  # mapping: AnsibleParserError("Invalid role definition.", obj=data),
  # parser-error rc=4 with no play banner. The Origin block comes from the
  # offending VALUE - a scalar or sequence carries its tagged position (the
  # excerpt-and-caret block), a bare bool carries no tag at all and renders
  # "Origin: <unknown>" plus its Python repr, and a null value renders the
  # [ERROR] line alone (SourceContext.from_value returns None for None) -
  # live-verified vs 2.21.6 for int, bool, list and null entries.
  class InvalidRoleDefinitionError < RenderedError
    def initialize(render : String)
      super(render, fallback: "Invalid role definition.")
    end
  end

  # A roles:/dependencies: entry naming a role not found on disk: real refuses
  # the whole run immediately rc=1 (verified); typed so it is not softened into
  # a dropped play by the per-play rescue.
  class RoleNotFoundError < OptionalRenderError
    # The fully rendered stderr block is nil for raises from deeper in the
    # role loader (meta dependencies), which render message-only.

    # The declaring role's own dir, set only when this raise came from a
    # meta/main.yml DEPENDENCY load. #load_meta_dependencies reads it back to
    # tell a raise about the entry it is processing from a nested
    # dependency's own, already rendered one, instead of parsing the wording.
    property dependency_declaring_dir : String?

    def initialize(message : String, render : String? = nil, @dependency_declaring_dir : String? = nil)
      super(message, render)
    end

    def exit_code : Int32
      1
    end
  end

  # A role's meta/main.yml dependencies forming a cycle (a role listing
  # itself, or any A->B->A chain). Ansible loads meta dependencies
  # eagerly and recursively with NO cycle check - Role.load simply
  # recurses until it hits Python's recursion limit, and the
  # RecursionError surfaces as a whole-run refusal (rc=1, on STDERR,
  # with an Origin block at the dependency entry that closed the loop,
  # live-verified vs 2.19.11) regardless of allow_duplicates. A separate
  # class from RoleNotFoundError because the executor's include-role
  # rescue chain reroutes that one per task; a cycle is a load-time
  # refusal in Ansible, never a per-task skip.
  class RoleDependencyCycleError < OptionalRenderError
    # The render is attached by #load_meta_dependencies, which owns the
    # declaring role's meta/main.yml source map - the loader raise site
    # itself has no source context.
    def exit_code : Int32
      1
    end
  end

  # Role vars/defaults top level not a mapping: AnsibleParserError at role load,
  # single [ERROR]: line, rc=4, no Origin (live-verified vs 2.21.6, issue #1129).
  # <subdir>/main.yml wording is hardcoded. Carries the rendered line.
  class RoleVarsNotDictError < RenderedError
    def initialize(render : String)
      super(render, fallback: "role vars file must contain a dictionary of variables")
    end
  end

  # Static import paths may use only parse-time-known vars (never facts):
  # referencing one is a fatal load error rc=4 (verified minimal repro).
  # import_role: NAME failures are rc=1 instead (2.19.4) - hence separate
  # classes; both bypass the per-task rescue like RemovedActionError.
  class StaticImportRoleUndefinedError < OptionalRenderError
    def exit_code : Int32
      1
    end
  end

  # Static import_role: *_from: naming a missing role file: plain [ERROR]:,
  # no Origin, rc=4 (live-verified vs 2.19.11); no *_from: at all is fine.
  class RoleTasksFromFileError < Exception
    include TypedRefusal
  end

  # The same missing-<subdir>_from: failure for a DYNAMIC include_role:,
  # where real hits it while compiling the role at run time: the include
  # statement fails with the plain "[ERROR]: Could not find specified
  # file in role: <subdir>/<from>" line (no Origin block) and a fatal
  # result, halting the play for that host. See RoleLoader's
  # raise_if_role_from_missing.
  class RoleFromFileMissingError < Exception
  end

  # Literal vars_files: entry found but unreadable (a directory): DataLoader's
  # OSError is an AnsibleParserError rc=4 before any PLAY (live-verified vs
  # 2.21.6). A MISSING candidate is tolerated and keeps searching.
  class VarsFilesUnreadableError < UnreadableFileError
  end

  # vars_files: top level neither mapping nor list of mappings: rc=4 before any
  # PLAY (live-verified vs 2.21.6); Origin at the offending node, file-level
  # for bare number/bool nodes (issue #3444).
  class InvalidVarsFileError < RenderedError
    def initialize(render : String)
      super(render, fallback: "Invalid variable file contents.")
    end
  end

  class StaticImportUndefinedError < OptionalRenderError
    # The full [ERROR] block is nil when no source position is known -
    # krikri-playbook.cr then falls back to the generic parse-error print.
    # The message stays the plain text other rescue sites display.
    def print_refusal : Nil
      if render
        STDERR.print render
      else
        STDERR.puts "Error parsing playbook:".colorize(:red).bold
        STDERR.puts "  #{message}".colorize(:red)
      end
    end
  end

  abstract class StaticImportRefusalError < RenderedError
    def initialize(render : String)
      super(render, message_line(render), exit_code: 1)
    end

    # Single-line blocks use the whole render; a multi-line block keeps its
    # second line as the message, preserving the previous inherited shape.
    private def message_line(render : String) : String
      render.lines[1]? || render
    end
  end

  # Static import path resolving to a missing file: whole run aborts (verified
  # vs 2.19.11; lucascbeyeler.zimbra, round 900185). Byte shape is 2.21.6's
  # DataLoader AnsibleFileNotFound: [ERROR]: line, no Origin, rc=1.
  class StaticImportMissingFileError < StaticImportRefusalError
  end

  # A static import whose target EXISTS but cannot be read as a file (a
  # directory is the reachable case). ansible's DataLoader.load_from_file
  # turns the OSError into ONE "[ERROR]: An error occurred while trying
  # to read the file '<path>': [Errno 21] Is a directory: '<path>'" line
  # on stderr with parser-error rc=4, before any play output. Shares the
  # vars_files loader's UnreadableFileError render and rc=4 refusal.
  class StaticImportUnreadableFileError < UnreadableFileError
  end

  abstract class NonStringFileCrashError < RenderedError
    def initialize(render : String)
      super(render, render.lines[0], exit_code: 250)
    end
  end

  # Play-level static import with non-string `file:` scalar: real dies uncaught
  # (path_dwim len() TypeError, both tracebacks, rc=250; live-verified vs
  # 2.21.6, issues #934/#945/#1122) - counterfeited here. Role/block/nested
  # imports keep the missing-file render.
  class StaticImportNonStringFileError < NonStringFileCrashError
  end

  # A static import whose statement itself carries a `loop:`/`with_*:`
  # keyword. ansible-core rejects that at playbook load (helpers.py:
  # load_list_of_tasks, after TaskInclude.check_options) with
  # "You cannot use loops on 'import_tasks' statements." and parser-error
  # rc=4, before any play output - a loop belongs on include_tasks:. The
  # origin is the import statement's own mapping start, so the render is
  # built at the raise site where the source map lives.
  class StaticImportLoopError < IncludeDirectiveError
    def initialize(render : String? = nil)
      super(render || "#{ERROR_PREFIX}You cannot use loops on 'import_tasks' statements. You should use 'include_tasks' instead.\n")
    end
  end

  # ansible-core's Task._preprocess_with_loop raises plain AnsibleError
  # (rc=1, not the parser-error 4) for a with_*: lookup keyword that has
  # no value or that repeats a loop already assigned in the same
  # statement. Shares StaticImportMissingFileError's rc=1 render/exit
  # contract through StaticImportRefusalError; the render is the
  # [ERROR] + Origin block real prints.
  class StaticImportLoopPreprocessError < StaticImportRefusalError
  end

  # A static import whose target file does not contain a task list. Real's
  # DataLoader returns the parsed document and load_list_of_tasks refuses
  # a non-list with AnsibleParserError, rc=4 before any play output. An
  # empty document/collection is not refused - `if not data` warns
  # "file ... is empty and had no tasks to include" and carries on - so
  # only a truthy non-list reaches this class.
  class ImportedTasksNotListError < IncludeDirectiveError
  end

  # A role whose tasks/handlers entry file holds a truthy non-list
  # document. Real reaches it through the SAME assertion a static import
  # does, but Role._load_role_data wraps it in a parser error naming the
  # role and its default entry file, so the message differs even though
  # the origin block is identical - rc=4 with no play output for a
  # `roles:` entry, and after the include's TASK banner for
  # include_role: (live-verified vs 2.21.6). A falsy document is not
  # refused (real skips it with `if task_data:`), so only a truthy
  # non-list reaches this class.
  class RoleTasksNotListError < IncludeDirectiveError
  end

  # A static import whose list contains a non-mapping entry (a bare scalar
  # or a nested list). ansible-core's load_list_of_tasks asserts on it,
  # Block._load wraps that assertion into the "A malformed block was
  # encountered while loading block: ..." parser error, and the run
  # refuses with rc=4. The render carries the whole `ds` list's Python
  # repr, which real prints both in the message and as the offending
  # object below an "<unknown>" origin (import_tasks review, live-verified
  # vs 2.21.6).
  class MalformedImportedTasksError < IncludeDirectiveError
  end

  # Dynamic include_tasks: non-string `file:`: same uncaught path_dwim crash but
  # at RUN time after the banner, rc=250 no recap (issue #1125) - its own
  # strategy-frame render (cf. the static-import class).
  class IncludeTasksNonStringFileError < NonStringFileCrashError
  end

  # register: value not a legal identifier (validated RAW, never templated):
  # whole run refused rc=4 (verified vs 2.19.11); bypasses the per-task rescue.
  class InvalidRegisterError < OptionalRenderError
    # ansible-core prints the Origin of the register VALUE itself (the
    # opening quote) with a caused-by chain; nil renders message-only, as
    # the source-less raise sites always did.
  end

  # Unknown handler notified at RUN time (TaskExecutor#notify_handlers): real
  # aborts rc=1 no recap - but only if the task actually fires (ok/skipped
  # tasks notify nothing; verified vs 2.19.4). Parse-time sweep was wrong both ways.
  class HandlerNotFoundError < Exception
    include TypedRefusal
  end

  # Tombstoned-removed names only: parse-time rc=4 refusal (verified vs 2.19.4,
  # even behind when:false). Unimplemented modules do NOT raise here - lazy
  # unavailable_module flow (round 811000); library/ modules still run.
  class UnresolvedModuleError < OptionalRenderError
    # ansible-core renders the couldn't-resolve refusal with an Origin block
    # when the source position is known; nil renders message-only, as the
    # source-less raise sites always did.
  end

  # Tombstone with its own removal message: load refusal rc=1 (not rc=4; probed
  # vs 2.19.11), even behind when:false. Carries [ERROR]+Origin render; nil
  # renders message-only. Render/initialize inherited from UnresolvedModuleError.
  class RemovedModuleError < UnresolvedModuleError
    def exit_code : Int32
      1
    end
  end

  # A `with_<lookup>:` keyword naming a lookup plugin a collected
  # plugin_routing.lookup tombstone removed (issue #3554). Real's
  # Task.preprocess_data asks the lookup loader for membership, which
  # raises AnsiblePluginRemovedError at LOAD time: rc=1, a bare [ERROR]
  # line with no Origin, before any play banner.
  class RemovedLookupError < OptionalRenderError
    def exit_code : Int32
      1
    end
  end
end
