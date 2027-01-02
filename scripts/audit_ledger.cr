# audit_ledger - per-file audit coverage ledger for the krikri tree.
#
# Enumerates every auditable file (or unit: a divergence fixture directory
# or one live/cases.txt row) from the tree itself, records audit status in
# the committed audit_ledger.tsv, and detects drift with --check.
#
#   bin/audit_ledger --sync                 # add new rows / demote drifted rows
#   bin/audit_ledger --auto                 # audit the next 10 units
#   bin/audit_ledger --next 12 [--kind K]   # next units to audit
#   bin/audit_ledger --mark PATH --status S --issues '#N' --note '...'
#   bin/audit_ledger --stale                # show stale rows + git delta
#   bin/audit_ledger --report [--json]      # per-kind coverage summary
#   bin/audit_ledger --check                # gate: exit 1 when out of sync
#   bin/audit_ledger audit [N] [--kind K] [--model M] [--log-file FILE] [--dry-run]
#                                           # run the audit-sweep skill via crush run
#
# Stdlib-only Crystal (no shards), so it builds small and runs from every
# krikri worktree without a sibling checkout or a suite compile.

require "digest/sha256"
require "file_utils"
require "json"
require "option_parser"
require "time"

module AuditLedger
  LEDGER_NAME = "audit_ledger.tsv"

  STATUSES = %w[pending audited findings stale skipped]
  KINDS    = %w[
    plugin engine helper executor parser lookup filter transport
    lint-core lint-rule entrypoint script test-unit test-integration
    test-lint divergence-case
  ]
  KIND_ORDER = %w[
    engine executor parser lookup filter transport
    helper plugin
    lint-core lint-rule
    entrypoint script
    test-unit test-integration test-lint divergence-case
  ]
  HEADER = "# path\tkind\tgroup\tstatus\taudited_version\taudited_commit\tcontent_hash\tissues\tnotes"

  # Machine-generated or vendored files excluded from the audit (with the
  # same reasons as the ignore list in AUDIT.md).
  GENERATED_SRC = Set{
    "src/krikri/ansible_config_definitions_data.cr",
    "src/krikri/ansible_plugin_config_definitions_data.cr",
    "src/krikri/builtin_module_names_data.cr",
    "src/krikri/collection_runtime_data.cr",
    "src/krikri/python_identifier_data.cr",
    "src/krikri/unicode_names_data.cr",
    "src/krikri/plugin_helpers/python_codecs.cr",
  }

  LIVE_CASES          = "test/fixtures/divergence/live/cases.txt"
  DEFAULT_AUDIT_MODEL = "neuralwatt/mimo-v2.6-pro-flex"
  AUTO_AUDIT_COUNT    = 10
  # While an audit batch runs, the ledger is re-read this often to report
  # per-unit progress; a quiet batch heartbeats every HEARTBEAT seconds.
  AUDIT_POLL_SECONDS      =  10
  AUDIT_HEARTBEAT_SECONDS = 300

  record Unit, path : String, kind : String, group : String
  record LiveRow, key : String, line : String

  class Row
    property path : String
    property kind : String
    property group : String
    property status : String
    property version : String
    property commit : String
    property hash : String
    property issues : String
    property notes : String

    def initialize(@path : String, @kind : String, @group : String, @status : String,
                   @version : String = "-", @commit : String = "-", @hash : String = "-",
                   @issues : String = "-", @notes : String = "-")
    end

    def to_tsv : String
      [@path, @kind, @group, @status, @version, @commit, @hash, @issues, @notes].join('\t')
    end
  end

  extend self

  # ---------------------------------------------------------------- helpers

  def relative(root : String, path : String) : String
    root_abs = File.expand_path(root)
    path_abs = File.expand_path(path)
    prefix = root_abs + "/"
    path_abs.starts_with?(prefix) ? path_abs[prefix.size..] : path_abs
  end

  def resolve_root : String
    cwd = Dir.current
    return cwd if File.exists?(File.join(cwd, "krikri-playbook.cr"))
    if exe = Process.executable_path
      parent = File.dirname(File.dirname(exe))
      return parent if File.exists?(File.join(parent, "krikri-playbook.cr"))
    end
    cwd
  end

  def plugin_names(root : String) : Set(String)
    names = Set(String).new
    Dir.glob(File.join(root, "plugins", "*.cr")).each do |abs|
      name = File.basename(abs, ".cr")
      names << name unless name.starts_with?(".")
    end
    names
  end

  def plugin_group(basename : String, plugins : Set(String)) : String
    return "module:#{basename}" if plugins.includes?(basename)
    best = ""
    plugins.each do |name|
      next unless basename.starts_with?(name + "_") || basename.starts_with?(name + ".")
      best = name if name.size > best.size
    end
    best.empty? ? "-" : "module:#{best}"
  end

  def src_kind_and_group(rel : String) : {String, String}
    base = File.basename(rel)
    kind = if rel.starts_with?("src/krikri/plugin_helpers/")
             "helper"
           elsif rel.starts_with?("src/krikri/task_executor/")
             "executor"
           elsif rel.starts_with?("src/krikri/playbook_parser/")
             "parser"
           elsif rel.starts_with?("src/krikri/lookups/")
             "lookup"
           elsif rel.starts_with?("src/krikri/filters/")
             "filter"
           elsif base.includes?("transport") || base.starts_with?("connection_") || base == "ssh_manager.cr"
             "transport"
           else
             "engine"
           end

    parent = File.dirname(rel)
    group = if parent == "src/krikri"
              "-"
            else
              "engine:#{File.basename(parent)}"
            end
    {kind, group}
  end

  # ------------------------------------------------------------ enumeration

  def enumerate(root : String) : Array(Unit)
    units = [] of Unit
    plugins = plugin_names(root)
    add_plugin_units(units, plugins)
    add_src_units(units, root, plugins)
    add_lint_units(units, root)
    add_entrypoint_units(units, root)
    add_script_units(units, root)
    add_test_units(units, root, plugins)
    add_divergence_units(units, root)
    units.sort_by!(&.path)
    units
  end

  private def add_plugin_units(units : Array(Unit), plugins : Set(String)) : Nil
    plugins.each do |name|
      units << Unit.new("plugins/#{name}.cr", "plugin", "module:#{name}")
    end
  end

  private def add_src_units(units : Array(Unit), root : String, plugins : Set(String)) : Nil
    Dir.glob(File.join(root, "src", "krikri", "**", "*.cr")).each do |abs|
      rel = relative(root, abs)
      next if GENERATED_SRC.includes?(rel)
      kind, group = src_kind_and_group(rel)
      if kind == "helper"
        mapped = plugin_group(File.basename(rel, ".cr"), plugins)
        group = mapped unless mapped == "-"
      end
      units << Unit.new(rel, kind, group)
    end
  end

  private def add_lint_units(units : Array(Unit), root : String) : Nil
    Dir.glob(File.join(root, "src", "krikri_lint", "**", "*.cr")).each do |abs|
      rel = relative(root, abs)
      kind = rel.starts_with?("src/krikri_lint/rules/") ? "lint-rule" : "lint-core"
      units << Unit.new(rel, kind, "-")
    end
  end

  private def add_entrypoint_units(units : Array(Unit), root : String) : Nil
    %w[krikri-playbook.cr krikri.cr krikri-lint.cr krikri-capture-case.cr krikri-ssm-pipe.cr].each do |rel|
      units << Unit.new(rel, "entrypoint", "-") if File.exists?(File.join(root, rel))
    end
  end

  private def add_script_units(units : Array(Unit), root : String) : Nil
    Dir.glob(File.join(root, "scripts", "*")).each do |abs|
      next unless File.file?(abs)
      rel = relative(root, abs)
      next unless %w[.cr .py .sh].includes?(File.extname(rel))
      units << Unit.new(rel, "script", "-")
    end
    Dir.glob(File.join(root, "testing", "**", "*")).each do |abs|
      next unless File.file?(abs)
      rel = relative(root, abs)
      next unless %w[.cr .py .sh].includes?(File.extname(rel))
      units << Unit.new(rel, "script", "testing")
    end
  end

  private def add_test_units(units : Array(Unit), root : String, plugins : Set(String)) : Nil
    Dir.glob(File.join(root, "test", "unit", "*.cr")).each do |abs|
      units << Unit.new(relative(root, abs), "test-unit", "-")
    end
    Dir.glob(File.join(root, "test", "integration", "*.cr")).each do |abs|
      rel = relative(root, abs)
      group = "-"
      if match = File.basename(rel).match(/\A(.+)_param_coverage_test\.cr\z/)
        name = match[1]
        group = "module:#{name}" if plugins.includes?(name)
      end
      units << Unit.new(rel, "test-integration", group)
    end
    Dir.glob(File.join(root, "test", "lint", "*.cr")).each do |abs|
      units << Unit.new(relative(root, abs), "test-lint", "-")
    end
  end

  private def add_divergence_units(units : Array(Unit), root : String) : Nil
    Dir.glob(File.join(root, "test", "integration", "divergence_cases", "*.cr")).each do |abs|
      rel = relative(root, abs)
      kase = File.basename(rel, ".cr")
      units << Unit.new(rel, "divergence-case", "corpus:#{kase}")
    end
    Dir.glob(File.join(root, "test", "fixtures", "divergence", "*")).each do |abs|
      next unless File.directory?(abs)
      name = File.basename(abs)
      next if name == "live"
      units << Unit.new("test/fixtures/divergence/#{name}/", "divergence-case", "corpus:#{name}")
    end
    live_path = File.join(root, LIVE_CASES)
    return unless File.exists?(live_path)
    live_rows(root).each do |live|
      units << Unit.new("#{LIVE_CASES}##{live.key}", "divergence-case", "corpus:live:#{live.key}")
    end
  end

  # Live rows are keyed by issue (+ occurrence for duplicated issue numbers),
  # not physical line number, so inserting a row does not rename every later
  # unit and demote all of them to stale.
  def live_rows(root : String) : Array(LiveRow)
    live_path = File.join(root, LIVE_CASES)
    return [] of LiveRow unless File.exists?(live_path)
    counts = Hash(String, Int32).new(0)
    rows = [] of LiveRow
    File.read_lines(live_path).each do |line|
      next if line.strip.empty? || line.starts_with?("#")
      issue = line.split('\t').first? || ""
      counts[issue] += 1
      key = counts[issue] == 1 ? issue : "#{issue}##{counts[issue]}"
      rows << LiveRow.new(key, line)
    end
    rows
  end

  # --------------------------------------------------------------- hashing

  def virtual_live_line?(path : String) : Bool
    path.starts_with?(LIVE_CASES + "#")
  end

  def live_row_for(root : String, path : String) : LiveRow?
    return nil unless virtual_live_line?(path)
    key = path[(LIVE_CASES.size + 1)..]
    live_rows(root).find { |live| live.key == key }
  end

  def digest_file(digest : Digest::SHA256, abs : String) : Nil
    buf = Bytes.new(65536)
    File.open(abs, "rb") do |io|
      while (n = io.read(buf)) > 0
        digest.update(buf[0, n])
      end
    end
  end

  def digest_unit(digest : Digest::SHA256, root : String, path : String) : Bool
    if virtual_live_line?(path)
      live = live_row_for(root, path)
      return false unless live
      digest.update(live.line.chomp)
      return true
    end

    abs = File.join(root, path)
    if path.ends_with?("/")
      files = Dir.glob(File.join(abs, "**", "*")).select { |file| File.file?(file) }
      files.sort!
      files.each do |file|
        rel = relative(abs, file)
        digest.update(rel)
        digest.update(Bytes.new(1_u8))
        digest_file(digest, file)
        digest.update(Bytes.new(1_u8))
      end
      true
    elsif File.file?(abs)
      digest_file(digest, abs)
      true
    else
      false
    end
  end

  def content_hash(root : String, path : String) : String?
    digest = Digest::SHA256.new
    digest_unit(digest, root, path) ? digest.final.hexstring : nil
  end

  def unit_size(root : String, path : String) : Int64
    if virtual_live_line?(path)
      live = live_row_for(root, path)
      return live ? live.line.bytesize.to_i64 : 0_i64
    end
    abs = File.join(root, path)
    if path.ends_with?("/")
      Dir.glob(File.join(abs, "**", "*")).sum { |file| File.file?(file) ? File.size(file).to_i64 : 0_i64 }
    elsif File.file?(abs)
      File.size(abs).to_i64
    else
      0_i64
    end
  end

  # ----------------------------------------------------------------- git

  def git(root : String, args : Array(String)) : {String, String, Int32}
    stdout_io = IO::Memory.new
    stderr_io = IO::Memory.new
    status = Process.run("git", args, chdir: root, output: stdout_io, error: stderr_io)
    {stdout_io.to_s, stderr_io.to_s, status.exit_code}
  end

  def current_version(root : String) : String
    path = File.join(root, "src", "krikri", "version.cr")
    return "-" unless File.exists?(path)
    if m = File.read(path).match(/VERSION\s*=\s*"([^"]+)"/)
      m[1]
    else
      "-"
    end
  end

  def current_commit(root : String) : String
    output, _, code = git(root, ["rev-parse", "--short", "HEAD"])
    code == 0 ? output.strip : "-"
  end

  # ---------------------------------------------------------------- ledger

  def ledger_path(root : String) : String
    File.join(root, LEDGER_NAME)
  end

  def parse_ledger(content : String) : {Array(Row), Array(String)}
    rows = [] of Row
    errors = [] of String
    content.each_line.with_index(1) do |line, lineno|
      next if line.starts_with?("#")
      next if line.strip.empty?
      fields = line.chomp.split('\t')
      if fields.size != 9
        errors << "line #{lineno}: expected 9 tab-separated columns, got #{fields.size}"
        next
      end
      path, kind, group, status, version, commit, hash, issues, notes = fields
      if path.empty?
        errors << "line #{lineno}: empty path"
        next
      end
      unless KINDS.includes?(kind)
        errors << "line #{lineno}: unknown kind #{kind.inspect} for #{path}"
        next
      end
      unless STATUSES.includes?(status)
        errors << "line #{lineno}: unknown status #{status.inspect} for #{path}"
        next
      end
      rows << Row.new(path, kind, group, status, version, commit, hash, issues, notes)
    end
    {rows, errors}
  end

  def read_ledger(root : String) : {Array(Row), Array(String)}
    path = ledger_path(root)
    return {[] of Row, ["#{LEDGER_NAME} not found; run bin/audit_ledger --sync"]} unless File.exists?(path)
    parse_ledger(File.read(path))
  end

  def write_ledger(root : String, rows : Array(Row)) : Nil
    sorted = rows.sort_by(&.path)
    content = String.build do |io|
      io << HEADER << '\n'
      sorted.each { |row| io << row.to_tsv << '\n' }
    end
    path = ledger_path(root)
    return if File.exists?(path) && File.read(path) == content
    # Write-then-rename so concurrent readers (the audit progress poller)
    # never see a half-written ledger.
    tmp = "#{path}.tmp.#{Process.pid}"
    File.write(tmp, content)
    File.rename(tmp, path)
  end

  def normalize_issue_list(value : String) : String
    items = value.split(',').map(&.strip).reject { |item| item.empty? || item == "-" }
    items.empty? ? "-" : items.join(',')
  end

  def sanitize_note(value : String) : String
    note = value.gsub(/[\t\r\n]+/, " ").strip
    note.empty? ? "-" : note
  end

  # --------------------------------------------------------------- checks

  def integrity_problems(root : String) : Array(String)
    problems = [] of String
    rows, errors = read_ledger(root)
    problems.concat(errors)
    units = enumerate(root)
    by_path = {} of String => Unit
    units.each { |unit| by_path[unit.path] = unit }

    seen = Set(String).new
    rows.each do |row|
      problems << "duplicate row: #{row.path}" if seen.includes?(row.path)
      seen << row.path
      problems << "dead row (path not in tree): #{row.path}" unless by_path.has_key?(row.path)
      if row.status != "pending" && !row.hash.matches?(/\A[0-9a-f]{64}\z/)
        problems << "missing/malformed content_hash for #{row.status} row: #{row.path}"
      end
    end
    units.each do |unit|
      problems << "missing row: #{unit.path}" unless seen.includes?(unit.path)
    end
    problems
  end

  def check_problems(root : String) : Array(String)
    problems = integrity_problems(root)
    rows, _ = read_ledger(root)
    rows.each do |row|
      next unless row.status == "audited" || row.status == "findings"
      current = content_hash(root, row.path)
      next if current.nil?
      if row.hash != current
        problems << "drifted (#{row.status} row): #{row.path} (recorded #{row.hash[0, 12]}..., current #{current[0, 12]}...)"
      end
    end
    problems
  end

  # ---------------------------------------------------------------- actions

  def cmd_sync(root : String, force : Bool = false, io : IO = STDOUT) : Int32
    existing_rows = [] of Row
    if File.exists?(ledger_path(root))
      existing_rows, errors = read_ledger(root)
      unless errors.empty?
        errors.each { |e| STDERR.puts "audit_ledger: #{e}" }
        if force
          STDERR.puts "audit_ledger: --force: discarding unparseable ledger lines"
        else
          STDERR.puts "audit_ledger: pass --sync --force to rebuild from the tree, preserving parseable rows"
          return 2
        end
      end
    end
    existing = {} of String => Row
    existing_rows.each { |row| existing[row.path] = row }

    units = enumerate(root)
    by_path = {} of String => Unit
    units.each { |unit| by_path[unit.path] = unit }

    added = 0
    demoted = 0
    removed = 0
    rows = [] of Row

    units.each do |unit|
      if row = existing[unit.path]?
        row.kind = unit.kind
        row.group = unit.group
        if row.status == "audited" || row.status == "findings"
          current = content_hash(root, unit.path)
          if current.nil? || row.hash != current
            row.status = "stale"
            demoted += 1
            io.puts "demoted: #{unit.path}"
          end
        end
        rows << row
      else
        rows << Row.new(unit.path, unit.kind, unit.group, "pending")
        added += 1
      end
    end

    existing_rows.each do |row|
      next if by_path.has_key?(row.path)
      removed += 1
      if row.status == "pending"
        io.puts "vanished: #{row.path} (removed)"
      else
        STDERR.puts "audit_ledger: warning: vanished path #{row.path} (#{row.status}) removed; audit metadata discarded"
      end
    end

    write_ledger(root, rows)
    io.puts "audit_ledger: #{rows.size} rows (#{added} added, #{demoted} demoted to stale, #{removed} removed)"
    0
  end

  def reference_term(unit : Unit) : String
    if virtual_live_line?(unit.path)
      unit.path
    elsif unit.path.ends_with?("/")
      File.basename(unit.path.chomp("/"))
    else
      File.basename(unit.path)
    end
  end

  def reference_counts(root : String, terms : Array(String)) : Hash(String, Int32)
    counts = Hash(String, Int32).new(0)
    unique = terms.reject(&.empty?)
    unique.uniq!
    return counts if unique.empty?
    args = ["grep", "-o", "-w", "-F"]
    unique.each { |term| args << "-e" << term }
    args.concat(["--", "*.cr", "*.py", "*.sh"])
    output, _, code = git(root, args)
    return counts unless code == 0 || code == 1
    seen = Set(String).new
    output.each_line do |line|
      idx = line.rindex(':')
      next unless idx
      path = line[0...idx]
      term = line[(idx + 1)..]
      key = "#{term}\0#{path}"
      next if seen.includes?(key)
      seen << key
      counts[term] += 1
    end
    counts
  end

  private def validate_next(count : Int32, kind_filter : String?) : Bool
    if count <= 0
      STDERR.puts "audit_ledger: --next needs a positive integer"
      return false
    end
    if kind_filter && !KINDS.includes?(kind_filter)
      STDERR.puts "audit_ledger: unknown kind #{kind_filter.inspect}"
      return false
    end
    true
  end

  def pick_next(rows : Array(Row), units : Array(Unit), root : String, count : Int32, kind_filter : String?) : Array(Row)
    unit_by_path = {} of String => Unit
    units.each { |unit| unit_by_path[unit.path] = unit }

    pending = rows.select { |row| row.status == "pending" || row.status == "stale" }
    pending = pending.select { |row| row.kind == kind_filter } if kind_filter

    remaining = count
    picked = [] of Row
    KIND_ORDER.each do |kind|
      break if remaining <= 0
      candidates = pending.select { |row| row.kind == kind && unit_by_path.has_key?(row.path) }
      next if candidates.empty?
      counts = reference_counts(root, candidates.map { |row| reference_term(unit_by_path[row.path]) })
      scored = candidates.map do |row|
        unit = unit_by_path[row.path]
        term = reference_term(unit)
        {row: row, refs: counts[term]? || 0, size: unit_size(root, unit.path)}
      end
      scored.sort! do |a, b|
        comp = b[:refs] <=> a[:refs]
        comp = b[:size] <=> a[:size] if comp == 0
        comp = a[:row].path <=> b[:row].path if comp == 0
        comp
      end
      scored.first(remaining).each do |entry|
        picked << entry[:row]
        remaining -= 1
      end
    end
    picked
  end

  def cmd_next(root : String, count : Int32, kind_filter : String?) : Int32
    return 2 unless validate_next(count, kind_filter)
    rows, errors = read_ledger(root)
    unless errors.empty?
      errors.each { |e| STDERR.puts "audit_ledger: #{e}" }
      return 2
    end
    picked = pick_next(rows, enumerate(root), root, count, kind_filter)
    picked.each { |row| puts "#{row.path}\t#{row.kind}\t#{row.group}" }
    picked.empty? ? 1 : 0
  end

  def cmd_mark(root : String, path : String, status : String, issues : String?, note : String?, io : IO = STDOUT) : Int32
    unless STATUSES.includes?(status)
      STDERR.puts "audit_ledger: unknown status #{status.inspect} (expected one of #{STATUSES.join(", ")})"
      return 2
    end
    rows, errors = read_ledger(root)
    unless errors.empty?
      errors.each { |e| STDERR.puts "audit_ledger: #{e}" }
      return 2
    end
    row = rows.find { |candidate| candidate.path == path } ||
          rows.find { |candidate| candidate.path.chomp("/") == path.chomp("/") }
    unless row
      STDERR.puts "audit_ledger: #{path} is not in #{LEDGER_NAME}; run bin/audit_ledger --sync first"
      return 2
    end

    row.status = status
    if status == "pending"
      row.version = "-"
      row.commit = "-"
      row.hash = "-"
    else
      current = content_hash(root, row.path)
      if current.nil?
        STDERR.puts "audit_ledger: cannot hash #{row.path} (path missing from tree)"
        return 2
      end
      row.version = current_version(root)
      row.commit = current_commit(root)
      row.hash = current
    end
    row.issues = normalize_issue_list(issues) if issues
    row.notes = sanitize_note(note) if note
    write_ledger(root, rows)
    io.puts "marked #{row.path} as #{row.status}"
    0
  end

  def cmd_stale(root : String) : Int32
    rows, errors = read_ledger(root)
    unless errors.empty?
      errors.each { |e| STDERR.puts "audit_ledger: #{e}" }
      return 2
    end
    stale = rows.select { |row| row.status == "stale" }
    stale.sort_by!(&.path)
    if stale.empty?
      puts "no stale rows"
      return 0
    end
    stale.each do |row|
      puts "#{row.path} (#{row.kind})"
      if row.commit == "-" || virtual_live_line?(row.path)
        puts "  (no audited_commit recorded)"
        next
      end
      git_path = row.path.ends_with?("/") ? row.path.chomp("/") : row.path
      output, error_output, code = git(root, ["log", "--oneline", "#{row.commit}..HEAD", "--", git_path])
      if code != 0
        puts "  (git log failed: #{error_output.strip})"
        next
      end
      lines = output.lines.reject(&.strip.empty?)
      if lines.empty?
        puts "  (no commits since #{row.commit})"
      else
        lines.each { |line| puts "  #{line}" }
      end
    end
    0
  end

  def cmd_report(root : String, as_json : Bool) : Int32
    rows, errors = read_ledger(root)
    unless errors.empty?
      errors.each { |e| STDERR.puts "audit_ledger: #{e}" }
      return 2
    end

    kinds_present = KIND_ORDER.select { |kind| rows.any? { |row| row.kind == kind } }
    issues = Set(String).new
    rows.each do |row|
      next if row.issues == "-"
      row.issues.split(',').each do |issue|
        cleaned = issue.strip
        issues << cleaned unless cleaned.empty? || cleaned == "-"
      end
    end
    sorted_issues = issues.to_a.sort_by { |i| {i.lstrip('#').to_i, i} }

    stats = Hash(String, Hash(String, Int64)).new
    kinds_present.each do |kind|
      subset = rows.select { |row| row.kind == kind }
      stats[kind] = kind_stats(subset)
    end
    totals = kind_stats(rows)

    if as_json
      report_json = JSON.build do |json|
        json.object do
          json.field("total", totals["total"])
          json.field("audited", totals["audited"])
          json.field("findings", totals["findings"])
          json.field("stale", totals["stale"])
          json.field("pending", totals["pending"])
          json.field("skipped", totals["skipped"])
          json.field("coverage_pct", coverage_pct(totals))
          json.field("by_kind") do
            json.object do
              kinds_present.each do |kind|
                values = stats[kind]
                json.field(kind) do
                  json.object do
                    json.field("total", values["total"])
                    json.field("audited", values["audited"])
                    json.field("findings", values["findings"])
                    json.field("stale", values["stale"])
                    json.field("pending", values["pending"])
                    json.field("skipped", values["skipped"])
                    json.field("coverage_pct", coverage_pct(values))
                  end
                end
              end
            end
          end
          json.field("open_issues") do
            json.array do
              sorted_issues.each { |issue| json.string(issue) }
            end
          end
        end
      end
      puts report_json
    else
      puts "kind\ttotal\taudited\tfindings\tstale\tpending\tskipped\tcoverage"
      kinds_present.each do |kind|
        values = stats[kind]
        puts "#{kind}\t#{values["total"]}\t#{values["audited"]}\t#{values["findings"]}\t#{values["stale"]}\t#{values["pending"]}\t#{values["skipped"]}\t#{format_pct(values)}"
      end
      puts "TOTAL\t#{totals["total"]}\t#{totals["audited"]}\t#{totals["findings"]}\t#{totals["stale"]}\t#{totals["pending"]}\t#{totals["skipped"]}\t#{format_pct(totals)}"
      puts "stale: #{totals["stale"]}"
      puts "open issues: #{sorted_issues.empty? ? "none" : sorted_issues.join(" ")}"
    end
    0
  end

  def kind_stats(rows : Array(Row)) : Hash(String, Int64)
    stats = {
      "total"    => rows.size.to_i64,
      "audited"  => 0_i64,
      "findings" => 0_i64,
      "stale"    => 0_i64,
      "pending"  => 0_i64,
      "skipped"  => 0_i64,
    }
    rows.each do |row|
      case row.status
      when "audited"  then stats["audited"] += 1
      when "findings" then stats["findings"] += 1
      when "stale"    then stats["stale"] += 1
      when "pending"  then stats["pending"] += 1
      when "skipped"  then stats["skipped"] += 1
      end
    end
    stats
  end

  def coverage_pct(stats : Hash(String, Int64)) : Float64
    total = stats["total"]
    return 0.0 if total == 0
    covered = stats["audited"] + stats["findings"]
    ((covered * 1000.0 / total).round / 10.0)
  end

  def format_pct(stats : Hash(String, Int64)) : String
    sprintf("%.1f%%", coverage_pct(stats))
  end

  def cmd_check(root : String) : Int32
    problems = check_problems(root)
    if problems.empty?
      rows, _ = read_ledger(root)
      puts "audit ledger in sync (#{rows.size} rows)"
      return 0
    end
    problems.each { |problem| puts "audit_ledger: #{problem}" }
    puts "audit_ledger: ledger is out of sync with the tree; run bin/audit_ledger --sync and commit"
    1
  end

  # ------------------------------------------------------------------ main

  record Options, action : String?, next_count : Int32, kind_filter : String?,
    mark_path : String?, status : String?, issues : String?, note : String?,
    as_json : Bool, show_help : Bool, force : Bool, usage : String

  private def parse_options(argv : Array(String)) : Options
    action : String? = nil
    next_count = 0
    kind_filter : String? = nil
    mark_path : String? = nil
    status : String? = nil
    issues : String? = nil
    note : String? = nil
    as_json = false
    show_help = false
    force = false

    parser = OptionParser.new do |option_parser|
      option_parser.banner = "Usage: audit_ledger [options]\n       audit_ledger --auto [--model M] [--log-file FILE] [--dry-run]\n       audit_ledger audit [N] [--kind K] [--model M] [--log-file FILE] [--dry-run]"
      option_parser.on("--sync", "Add pending rows for new files; demote drifted audited rows to stale") do
        action = conflict(action, "sync")
      end
      option_parser.on("--next N", "Print the next N pending/stale units to audit") do |value|
        action = conflict(action, "next")
        next_count = value.to_i? || -1
      end
      option_parser.on("--kind K", "Restrict --next to one kind") { |value| kind_filter = value }
      option_parser.on("--mark PATH", "Record an audit result for PATH") do |value|
        action = conflict(action, "mark")
        mark_path = value
      end
      option_parser.on("--status S", "Status for --mark (pending|audited|findings|stale|skipped)") { |value| status = value }
      option_parser.on("--issues LIST", "Comma-separated issue numbers for --mark") { |value| issues = value }
      option_parser.on("--note TEXT", "One-line note for --mark") { |value| note = value }
      option_parser.on("--stale", "List stale rows with their git delta since the audit") do
        action = conflict(action, "stale")
      end
      option_parser.on("--report", "Per-kind coverage report") do
        action = conflict(action, "report")
      end
      option_parser.on("--json", "Machine-readable --report output") { as_json = true }
      option_parser.on("--check", "Exit 1 when the ledger is out of sync with the tree") do
        action = conflict(action, "check")
      end
      option_parser.on("--force", "With --sync: rebuild despite malformed ledger lines") do
        force = true
      end
      option_parser.on("-h", "--help", "Show this help") do
        show_help = true
      end
    end

    parser.parse(argv)
    Options.new(action, next_count, kind_filter, mark_path, status, issues, note, as_json, show_help, force, parser.to_s)
  end

  def audit_prompt(count : Int32, kind_filter : String?) : String
    scope = kind_filter ? " (#{kind_filter} kind only)" : ""
    kind_flag = kind_filter ? " --kind #{kind_filter}" : ""
    "Read .claude/skills/audit-sweep/SKILL.md and AUDIT.md, then run one audit-sweep batch for the next #{count} units#{scope}: first run bin/audit_ledger --next #{count}#{kind_flag}. Follow the skill's read-only subagent review, central confirmation against real ansible-core 2.21.6, issue filing, --mark, and one commit per batch. Mark each unit's ledger row with bin/audit_ledger --mark the moment that unit is confirmed, before moving on to the next unit - never in one burst at the end of the batch, so the launcher streams per-unit progress. Do not fix findings in this run."
  end

  def audit_args(root : String, count : Int32, kind_filter : String?, model : String?, log_file : String?) : Array(String)
    args = ["run", "--yolo", "--cwd", root, "--model", model || DEFAULT_AUDIT_MODEL, "--reasoning-effort", "medium"]
    args.concat(["--log-file", log_file]) if log_file
    args << audit_prompt(count, kind_filter)
    args
  end

  private def select_audit_targets(root : String, count : Int32, kind_filter : String?) : Array(Row)?
    rows, errors = read_ledger(root)
    unless errors.empty?
      errors.each { |e| STDERR.puts "audit_ledger: #{e}" }
      return nil
    end
    pick_next(rows, enumerate(root), root, count, kind_filter)
  end

  def audit_log_path(root : String, log_file : String?) : String
    log_file ? File.expand_path(log_file, root) : File.join(root, ".crush", "logs", "crush.log")
  end

  def default_audit_log_file(root : String, picked : Array(Row)) : String
    log_file = if picked.size == 1
                 rel = picked[0].path.chomp("/")
                 File.join(root, ".crush", "logs", "audit", "#{rel}.log")
               else
                 first = File.basename(picked[0].path.chomp("/"))
                 File.join(root, ".crush", "logs", "audit", "batch-#{picked.size}-#{first}.log")
               end
    FileUtils.mkdir_p(File.dirname(log_file))
    log_file
  end

  def ledger_issue_set(root : String) : Set(String)
    issues = Set(String).new
    rows, errors = read_ledger(root)
    return issues unless errors.empty?
    rows.each do |row|
      next if row.issues == "-"
      row.issues.split(',').each do |issue|
        cleaned = issue.strip
        issues << cleaned unless cleaned.empty? || cleaned == "-"
      end
    end
    issues
  end

  private def audit_stamp : String
    Time.local.to_s("[%H:%M:%S]")
  end

  private def audit_parse_issues(value : String) : Set(String)
    issues = Set(String).new
    return issues if value == "-"
    value.split(',').each do |item|
      cleaned = item.strip
      issues << cleaned unless cleaned.empty? || cleaned == "-"
    end
    issues
  end

  private def audit_issue_phrase(created : Set(String)) : String
    plural = created.size == 1 ? "issue" : "issues"
    "#{created.size} #{plural} (#{created.to_a.sort.join(", ")})"
  end

  private def audit_result_text(row : Row, before : Set(String)) : String
    created = audit_parse_issues(row.issues) - before
    case row.status
    when "findings"
      created.empty? ? "- findings" : "- #{audit_issue_phrase(created)}"
    when "skipped"
      note = row.notes
      if note == "-" || note.empty?
        "- skipped"
      else
        note = "#{note[0, 77]}..." if note.size > 80
        "- skipped: #{note}"
      end
    else
      created.empty? ? "- clean" : "- #{audit_issue_phrase(created)}"
    end
  end

  # Prints one timestamped line per picked row whose ledger status has moved
  # off pending/stale since the batch started; returns how many it reported.
  private def audit_report_progress(picked : Array(Row), rows : Array(Row),
                                    before_by_path : Hash(String, Set(String)),
                                    printed : Set(String), counter_width : Int32) : Int32
    by_path = {} of String => Row
    rows.each { |row| by_path[row.path] = row }
    reported = 0
    picked.each do |row|
      next if printed.includes?(row.path)
      current = by_path[row.path]? || by_path[row.path.chomp("/")]?
      next unless current
      next if current.status == "pending" || current.status == "stale"
      printed << row.path
      reported += 1
      index = printed.size.to_s.rjust(counter_width)
      before = before_by_path[row.path]? || Set(String).new
      puts "#{audit_stamp} [#{index}/#{picked.size}] #{current.status.ljust(9)} #{row.path} #{audit_result_text(current, before)}"
      STDOUT.flush
    end
    reported
  end

  private def audit_log_size(log_path : String) : Int64
    File.exists?(log_path) ? File.size(log_path) : 0_i64
  end

  private def validate_audit(count : Int32, kind_filter : String?) : Bool
    if count <= 0
      STDERR.puts "audit_ledger: audit count must be a positive integer"
      return false
    end
    if kind_filter && !KINDS.includes?(kind_filter)
      STDERR.puts "audit_ledger: unknown kind #{kind_filter.inspect}"
      return false
    end
    true
  end

  def cmd_audit(argv : Array(String), root : String) : Int32
    count = 12
    positional = [] of String
    kind_filter : String? = nil
    model : String? = nil
    log_file : String? = nil
    dry_run = false
    show_help = false
    parser = OptionParser.new do |option_parser|
      option_parser.banner = "Usage: audit_ledger audit [N] [--auto] [--kind K] [--model M] [--log-file FILE] [--dry-run]"
      option_parser.on("--auto", "Audit the next #{AUTO_AUDIT_COUNT} units") { count = AUTO_AUDIT_COUNT }
      option_parser.on("--kind K", "Restrict the batch to one kind") { |value| kind_filter = value }
      option_parser.on("--model M", "Model passed to crush run (default #{DEFAULT_AUDIT_MODEL})") { |value| model = value }
      option_parser.on("--log-file FILE", "Write Crush logs to FILE instead of the default") { |value| log_file = value }
      option_parser.on("--dry-run", "Print the crush command without running it") { dry_run = true }
      option_parser.on("-h", "--help", "Show this help") { show_help = true }
      option_parser.unknown_args { |args| positional.concat(args) }
    end
    parser.parse(argv)
    if show_help
      puts parser
      return 0
    end
    unless positional.empty?
      parsed = positional.size == 1 ? positional[0].to_i? : nil
      if parsed.nil?
        STDERR.puts "audit_ledger: audit takes one positive integer count (got #{positional.join(" ")})"
        return 2
      end
      count = parsed
    end
    return 2 unless validate_audit(count, kind_filter)

    picked = select_audit_targets(root, count, kind_filter)
    return 2 unless picked
    if picked.empty?
      puts "No pending or stale units to audit."
      return 0
    end
    log_file ||= default_audit_log_file(root, picked)
    args = audit_args(root, count, kind_filter, model, log_file)
    if dry_run
      puts "crush #{args.map { |arg| arg.includes?(' ') ? arg.inspect : arg }.join(' ')}"
      return 0
    end
    unless Process.find_executable("crush")
      STDERR.puts "audit_ledger: cannot run crush (not found in PATH)"
      return 2
    end
    log_path = audit_log_path(root, log_file)
    puts "Batch: #{picked.size} units. Log: #{log_path}"
    STDOUT.flush
    run_audit_batch(root, args, picked, log_path)
  end

  private def audit_spawn_crush(args : Array(String), root : String) : Channel(Int32)
    status_channel = Channel(Int32).new
    spawn do
      status_channel.send(
        begin
          Process.run("crush", args, chdir: root).exit_code
        rescue ex
          STDERR.puts "audit_ledger: crush run failed: #{ex.message}"
          2
        end
      )
    end
    status_channel
  end

  private def audit_spawn_ticker : Channel(Nil)
    tick_channel = Channel(Nil).new
    spawn do
      loop do
        sleep AUDIT_POLL_SECONDS.seconds
        tick_channel.send(nil)
      end
    end
    tick_channel
  end

  private def audit_heartbeat_due?(now : Time, last_progress : Time,
                                   last_heartbeat : Time, done : Int32, total : Int32) : Bool
    done < total &&
      now - last_progress >= AUDIT_HEARTBEAT_SECONDS.seconds &&
      now - last_heartbeat >= AUDIT_HEARTBEAT_SECONDS.seconds
  end

  private def audit_format_bytes(bytes : Int64) : String
    return "0B" if bytes <= 0
    if bytes >= 1024_i64 * 1024_i64
      sprintf("%.1fMB", bytes / (1024.0 * 1024.0))
    elsif bytes >= 1024
      sprintf("%.1fKB", bytes / 1024.0)
    else
      "#{bytes}B"
    end
  end

  private def audit_log_age_seconds(now : Time, log_path : String) : Int64?
    return nil unless File.exists?(log_path)
    age = (now - File.info(log_path).modification_time).total_seconds.to_i64
    age < 0 ? 0_i64 : age
  rescue
    nil
  end

  private def audit_print_heartbeat(now : Time, started : Time, last_progress : Time,
                                    log_path : String, prev_log_size : Int64,
                                    log_size : Int64, done : Int32, total : Int32) : Nil
    idle_min = ((now - last_progress).total_seconds / 60).to_i
    elapsed_min = ((now - started).total_seconds / 60).to_i
    delta = log_size - prev_log_size
    growth = delta > 0 ? "log +#{audit_format_bytes(delta)}" : "log unchanged"
    age = audit_log_age_seconds(now, log_path)
    log_state = if age.nil?
                  "no log yet"
                elsif age <= 15
                  "log active"
                else
                  "log quiet for #{age}s"
                end
    puts "#{audit_stamp} #{done}/#{total} marked - #{idle_min}m since last mark, #{elapsed_min}m elapsed, #{growth}, #{log_state}"
    STDOUT.flush
  end

  private def run_audit_batch(root : String, args : Array(String), picked : Array(Row), log_path : String) : Int32
    total = picked.size
    before_issues = ledger_issue_set(root)
    before_by_path = {} of String => Set(String)
    picked.each { |row| before_by_path[row.path] = audit_parse_issues(row.issues) }
    counter_width = total.to_s.size
    printed = Set(String).new

    status_channel = audit_spawn_crush(args, root)
    tick_channel = audit_spawn_ticker

    started = Time.local
    last_progress = started
    last_heartbeat = started
    last_log_size = audit_log_size(log_path)
    status = 0
    loop do
      select
      when code = status_channel.receive
        status = code
        break
      when tick_channel.receive
        now = Time.local
        rows, errors = read_ledger(root)
        next unless errors.empty?
        if audit_report_progress(picked, rows, before_by_path, printed, counter_width) > 0
          last_progress = now
          last_log_size = audit_log_size(log_path)
        end
        if audit_heartbeat_due?(now, last_progress, last_heartbeat, printed.size, total)
          log_size = audit_log_size(log_path)
          audit_print_heartbeat(now, started, last_progress, log_path, last_log_size, log_size, printed.size, total)
          last_heartbeat = now
          last_log_size = log_size
        end
      end
    end

    rows, errors = read_ledger(root)
    audit_report_progress(picked, rows, before_by_path, printed, counter_width) if errors.empty?
    created = (ledger_issue_set(root) - before_issues).size
    unit_word = printed.size == 1 ? "unit" : "units"
    issue_word = created == 1 ? "issue" : "issues"
    if status == 0
      puts "Audit Complete - #{printed.size}/#{total} #{unit_word}, #{created} #{issue_word} total"
    else
      puts "Audit Incomplete (exit #{status}) - #{printed.size}/#{total} #{unit_word}, #{created} #{issue_word} total"
    end
    STDOUT.flush
    status
  end

  def main(argv : Array(String)) : Int32
    if argv.first? == "audit"
      return cmd_audit(argv[1..], resolve_root)
    end
    if argv.first? == "--auto"
      return cmd_audit([AUTO_AUDIT_COUNT.to_s] + argv[1..], resolve_root)
    end
    options = parse_options(argv)
    if options.show_help || options.action.nil?
      puts options.usage
      return options.show_help ? 0 : 2
    end
    if options.force && options.action != "sync"
      STDERR.puts "audit_ledger: --force only applies to --sync"
      return 2
    end
    dispatch(options, resolve_root)
  rescue ex : OptionParser::Exception
    STDERR.puts "audit_ledger: #{ex.message}"
    2
  rescue ex
    STDERR.puts "audit_ledger: #{ex.message}"
    2
  end

  private def dispatch(options : Options, root : String) : Int32
    case options.action
    when "sync"   then cmd_sync(root, options.force)
    when "next"   then cmd_next(root, options.next_count, options.kind_filter)
    when "mark"   then dispatch_mark(options, root)
    when "stale"  then cmd_stale(root)
    when "report" then cmd_report(root, options.as_json)
    when "check"  then cmd_check(root)
    else               2
    end
  end

  private def dispatch_mark(options : Options, root : String) : Int32
    unless path = options.mark_path
      STDERR.puts "audit_ledger: --mark requires a path"
      return 2
    end
    unless status = options.status
      STDERR.puts "audit_ledger: --mark requires --status"
      return 2
    end
    cmd_mark(root, path, status, options.issues, options.note)
  end

  def conflict(current : String?, requested : String) : String
    if current && current != requested
      raise "only one action may be given (got --#{current} and --#{requested})"
    end
    requested
  end
end

program_name = File.basename(PROGRAM_NAME)
if program_name == "audit_ledger" || program_name.starts_with?("crystal-run-audit_ledger-")
  exit(AuditLedger.main(ARGV))
end
