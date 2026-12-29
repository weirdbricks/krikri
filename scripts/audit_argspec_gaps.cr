# audit_argspec_gaps - rank plugins by their untouched documented parameter
# surface, using data/argspecs.json (the generated Ansible argument specs)
# against the plugin source under plugins/<name>.cr.
#
#   bin/audit_argspec_gaps            # human-readable ranked table
#   bin/audit_argspec_gaps --json     # machine-readable list
#
# An option counts as "untouched" when its documented name appears nowhere
# in the plugin's source. Also reports whether a *_param_coverage_test.cr
# exists for the module. Used to order the plugin phase of the audit sweep.

require "json"
require "option_parser"

module AuditArgspecGaps
  extend self

  record Report, fqcn : String, plugin : String, total_options : Int32,
    missing : Array(String), coverage_test : String?

  def resolve_root : String
    cwd = Dir.current
    return cwd if File.exists?(File.join(cwd, "krikri-playbook.cr"))
    if exe = Process.executable_path
      parent = File.dirname(File.dirname(exe))
      return parent if File.exists?(File.join(parent, "krikri-playbook.cr"))
    end
    cwd
  end

  def relative(root : String, path : String) : String
    prefix = File.expand_path(root) + "/"
    abs = File.expand_path(path)
    abs.starts_with?(prefix) ? abs[prefix.size..] : abs
  end

  def collect(root : String) : Array(Report)
    specs = JSON.parse(File.read(File.join(root, "data", "argspecs.json"))).as_h
    plugins = {} of String => String
    Dir.glob(File.join(root, "plugins", "*.cr")).each do |abs|
      name = File.basename(abs, ".cr")
      next if name.starts_with?(".")
      plugins[name] = abs
    end

    coverage = {} of String => String
    Dir.glob(File.join(root, "test", "**", "*_param_coverage_test.cr")).each do |abs|
      if m = File.basename(abs).match(/\A(.+)_param_coverage_test\.cr\z/)
        coverage[m[1]] = relative(root, abs)
      end
    end

    reports = [] of Report
    specs.each do |fqcn, entry|
      simple = fqcn.split('.').last
      plugin_path = plugins[simple]?
      next unless plugin_path
      source = File.read(plugin_path)
      options = [] of String
      if opts = entry.as_h["options"]?.try(&.as_h?)
        options = opts.keys
      end
      missing = options.reject { |opt| source.includes?(opt) }
      reports << Report.new(
        fqcn: fqcn,
        plugin: "plugins/#{simple}.cr",
        total_options: options.size,
        missing: missing,
        coverage_test: coverage[simple]?,
      )
    end
    reports.sort! do |a, b|
      comp = b.missing.size <=> a.missing.size
      comp = b.total_options <=> a.total_options if comp == 0
      comp = a.fqcn <=> b.fqcn if comp == 0
      comp
    end
    reports
  end

  def main(argv : Array(String)) : Int32
    as_json = false
    show_help = false
    parser = OptionParser.new do |option_parser|
      option_parser.banner = "Usage: audit_argspec_gaps [--json]"
      option_parser.on("--json", "Write the ranked list as JSON") { as_json = true }
      option_parser.on("-h", "--help", "Show this help") do
        puts option_parser
        show_help = true
      end
    end

    begin
      parser.parse(argv)
    rescue ex
      STDERR.puts "audit_argspec_gaps: #{ex.message}"
      return 2
    end
    return 0 if show_help

    root = resolve_root
    reports = collect(root)
    with_gaps = reports.select { |report| !report.missing.empty? }
    with_tests = reports.count { |report| report.coverage_test }

    if as_json
      report_json = JSON.build do |json|
        json.array do
          with_gaps.each do |report|
            json.object do
              json.field("fqcn", report.fqcn)
              json.field("plugin", report.plugin)
              json.field("total_options", report.total_options)
              json.field("missing_count", report.missing.size)
              json.field("missing_options") do
                json.array do
                  report.missing.each { |opt| json.string(opt) }
                end
              end
              if test_path = report.coverage_test
                json.field("param_coverage_test", test_path)
              else
                json.field("param_coverage_test", nil)
              end
            end
          end
        end
      end
      puts report_json
    else
      puts "missing\ttotal\tfqcn\tcoverage_test\tmissing_options"
      with_gaps.each do |report|
        test_path = report.coverage_test || "-"
        puts "#{report.missing.size}\t#{report.total_options}\t#{report.fqcn}\t#{test_path}\t#{report.missing.join(',')}"
      end
      puts
      puts "#{reports.size} plugins with an argspec; #{with_gaps.size} have untouched documented options; #{with_tests} have a *_param_coverage_test.cr"
      puts "argspec keys with no plugins/<name>.cr: #{JSON.parse(File.read(File.join(root, "data", "argspecs.json"))).as_h.size - reports.size}"
    end
    0
  end
end

program_name = File.basename(PROGRAM_NAME)
if program_name == "audit_argspec_gaps" || program_name.starts_with?("crystal-run-audit_argspec_gaps-")
  exit(AuditArgspecGaps.main(ARGV))
end
