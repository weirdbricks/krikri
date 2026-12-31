require "yaml"
require "json"
require "colorize"

module Krikri
  VERSION = "0.9.444452"

  # The ansible-core release krikri's output is verified against, byte for
  # byte (see README "Compatibility target"). Also the value of the
  # `ansible_version` magic variable.
  ANSIBLE_TARGET_VERSION = "2.21.6"

  # Baked in at compile time via the same `--release` flag `build.sh`
  # passes through to `crystal build`. A timing-sensitive round run
  # against a debug binary is ~1.8x slower wall-clock than release on
  # identical work (measured on dev-sec os_hardening) - this lets
  # krikri-role-tester warn when a round launches on one, instead of
  # silently publishing inflated per-role timings.
  BUILD_FLAVOR = {{ flag?(:release) ? "release" : "debug" }}

  # Requested linkage, straight from the compiler's own --static flag:
  # Crystal defines `static` for --static builds on every build path, so
  # unlike the env-baked fields below this needs nothing passed through
  # build.sh to stay accurate.
  BUILD_LINKAGE = {{ flag?(:static) ? "static" : "dynamic" }}

  # TLS backend selection, from the -Duse_beryl/-Duse_openssl defines
  # (see AGENTS.md's TLS section): "beryl"/"openssl" when forced,
  # "default" when the compiler's own default is used.
  BUILD_TLS_BACKEND = {{ flag?(:use_beryl) ? "beryl" : (flag?(:use_openssl) ? "openssl" : "default") }}

  # Build provenance baked in by build.sh through the environment of
  # `crystal build`, answered by `--build-details`
  # (Krikri.build_details_json). The mtime-skip build cannot read its
  # flags back out of a binary's timestamps, so the binary carries them
  # itself - this replaced the old bin/.build-stamp sidecar, which could
  # be absent or drift out of sync with bin/. Anything build.sh didn't
  # pass (a manual `crystal build`, the minitest suite's own compiles)
  # embeds nil and reports "unknown".
  BUILD_COMMIT       = {{ env("KRIKRI_BUILD_COMMIT") }} || "unknown"
  BUILD_COMPILER_TAG = {{ env("KRIKRI_BUILD_COMPILER_TAG") }} || "unknown"
  BUILD_EXTRA_FLAGS  = {{ env("KRIKRI_BUILD_EXTRA_FLAGS") }} || ""

  # Baked into the binary at compile time (never read from disk at
  # runtime - a deployed binary has no shard.lock beside it), the same
  # way `Ansible --version` reports the exact jinja/pyyaml/python
  # versions it is actually running with.
  private SHARD_LOCK_TEXT = {{ read_file("#{__DIR__}/../../shard.lock") }}
  private SHARD_YML_TEXT  = {{ read_file("#{__DIR__}/../../shard.yml") }}

  # Parses a shard.lock's `shards:` section into {name => version}.
  # Line-based rather than YAML-lib based so it stays a pure, fixture-
  # testable function; the lock file's own emitted shape (2-space shard
  # names, 4-space keys) is stable across shards versions.
  def self.parse_shard_lock_versions(content : String) : Hash(String, String)
    versions = {} of String => String
    current : String? = nil
    content.each_line do |line|
      if name_match = line.match(/^  ([^\s:]+):\s*$/)
        current = name_match[1]
      elsif version_match = line.match(/^    version:\s*(\S+)\s*$/)
        versions[current.to_s] = version_match[1] if current
      end
    end
    versions
  end

  # Extracts the shard names listed under a top-level section header
  # (e.g. "dependencies:" / "development_dependencies:") of a shard.yml.
  def self.parse_shard_yml_section_names(content : String, section : String) : Array(String)
    names = [] of String
    in_section = false
    content.each_line do |line|
      if header_match = line.match(/^([^\s#].*?):\s*$/)
        in_section = header_match[1] == section
      elsif name_match = line.match(/^  ([^\s:]+):\s*$/)
        names << name_match[1] if in_section
      end
    end
    names
  end

  # Pin info per dependency under a top-level section header (e.g.
  # "dependencies:") of a shard.yml: {name => {github, tag, branch, commit}}
  # with nil for whatever the entry doesn't pin. Line-based like the parsers
  # above so it stays a pure, fixture-testable function.
  alias ShardYmlPin = {github: String?, tag: String?, branch: String?, commit: String?}

  def self.parse_shard_yml_dependency_pins(content : String, section : String) : Hash(String, ShardYmlPin)
    pins = {} of String => ShardYmlPin
    in_section = false
    current : String? = nil
    content.each_line do |line|
      if header_match = line.match(/^([^\s#].*?):\s*$/)
        in_section = header_match[1] == section
        current = nil
      elsif name_match = line.match(/^  ([^\s:]+):\s*$/)
        current = name_match[1]
        pins[current] = {github: nil, tag: nil, branch: nil, commit: nil} if in_section
      elsif field_match = line.match(/^    (github|tag|branch|commit):\s*(\S.*?)\s*$/)
        if in_section && (cur = current) && (existing = pins[cur]?)
          pins[cur] = update_pin_field(existing, field_match[1], field_match[2])
        end
      end
    end
    pins
  end

  private def self.update_pin_field(pin : ShardYmlPin, field : String, value : String) : ShardYmlPin
    case field
    when "github" then {github: value, tag: pin[:tag], branch: pin[:branch], commit: pin[:commit]}
    when "tag"    then {github: pin[:github], tag: value, branch: pin[:branch], commit: pin[:commit]}
    when "commit" then {github: pin[:github], tag: pin[:tag], branch: pin[:branch], commit: value}
    else               {github: pin[:github], tag: pin[:tag], branch: value, commit: pin[:commit]}
    end
  end

  # "0.9.0+git.commit.<sha>" -> "0.9.0" - the semantic version a user
  # comparing "what version of X am I running" actually wants, matching
  # how pip reports jinja2/pyyaml in `Ansible --version`.
  def self.semantic_shard_version(version : String) : String
    version.split('+').first
  end

  # Runtime dependency list (dev-only shards like ameba filtered out by
  # category, not by name), sorted for a stable, diffable listing.
  RUNTIME_DEPENDENCY_VERSIONS = begin
    dev_names = parse_shard_yml_section_names(SHARD_YML_TEXT, "development_dependencies")
    parse_shard_lock_versions(SHARD_LOCK_TEXT)
      .reject { |name, _| dev_names.includes?(name) }
      .map { |name, version| {name, semantic_shard_version(version)} }
      .sort_by! { |entry| entry[0] }
  end

  # Fork annotation per runtime dependency, keyed by shard name. Several
  # of the shards krikri ships are its own patched forks of upstream
  # libraries (identified by the weirdbricks GitHub owner in shard.yml,
  # which carries real behavioral changes, not just version pins); a
  # deployed binary should say which repo it was actually built from.
  # krikri-jinja, krikri-xml, krikri-aws-signer and krikri-aws-ssm are
  # krikri's own libraries, not forks, so they are annotated with their
  # repo and pin but not labeled "fork". `bz2` belongs here too: it is
  # krikri's own original libbz2 binding (modeled on naqvis/xz.cr), not
  # derived from an existing bz2 shard (issue #1754). `krikri-aws-ssm-rsh` is
  # krikri's own SSM byte-pipe bridge, extracted from krikri itself (see
  # OPENRSYNC_PLAN.md's Phase 6), so it is not a fork either.
  OWN_SHARDS = %w[krikri-jinja krikri-xml krikri-aws-signer krikri-aws-ssm bz2 krikri-aws-ssm-rsh]

  RUNTIME_DEPENDENCY_FORK_NOTES = begin
    notes = {} of String => String
    parse_shard_yml_dependency_pins(SHARD_YML_TEXT, "dependencies").each do |name, pin|
      next unless (github = pin[:github]) && github.starts_with?("weirdbricks/")
      suffix = ""
      if tag = pin[:tag]
        suffix = ", tag #{tag}"
      elsif branch = pin[:branch]
        suffix = ", branch #{branch}"
      elsif commit = pin[:commit]
        suffix = ", commit #{commit[0, 7]}"
      end
      notes[name] = " (#{github}#{OWN_SHARDS.includes?(name) ? "" : " fork"}#{suffix})"
    end
    # A local `path:` override of one of our own shards (development
    # checkout) carries no github/tag line in shard.yml; still annotate it
    # with its repository and checked-out version so --version stays
    # readable (and the own-shard pin is not silently blank).
    OWN_SHARDS.each do |name|
      next if notes.has_key?(name)
      entry = RUNTIME_DEPENDENCY_VERSIONS.find { |(dep, _)| dep == name }
      next unless entry
      notes[name] = " (weirdbricks/#{name}, tag v#{entry[1]})"
    end
    notes
  end

  def self.version_info(color : Bool = false) : String
    version_info("krikri", VERSION,
      "Fast, Ansible-compatible automation tool written in Crystal\n" \
      "Targets ansible-core #{ANSIBLE_TARGET_VERSION} (output-compatible)",
      color: color)
  end

  # Shared --version shape for every krikri binary (playbook, ad-hoc
  # CLI, lint): tool name/version, tagline, then the exact Crystal and
  # shard versions compiled in.
  #
  # `color` is passed by the CLIs as `Colorize.enabled?` (tty-gated,
  # with the ANSIBLE_FORCE_COLOR=1 override applied by the caller), so
  # redirected or piped output - and the unit specs - keep the plain,
  # byte-identical text; a terminal gets the header, build flavor,
  # Crystal version and shard names highlighted.
  def self.version_info(name : String, version : String, tagline : String, color : Bool = false) : String
    lines = [
      "#{name} #{version}",
      tagline,
      "",
      "Build: #{BUILD_FLAVOR}",
      "Crystal: #{Crystal::VERSION}",
      "Shards:",
    ]
    RUNTIME_DEPENDENCY_VERSIONS.each do |(dep, dep_version)|
      lines << "  #{dep}: #{dep_version}#{RUNTIME_DEPENDENCY_FORK_NOTES[dep]? || ""}"
    end
    return lines.join("\n") unless color

    String.build do |str|
      str << "#{name} #{version}".colorize.bold << '\n'
      str << tagline.colorize.dim << '\n'
      str << '\n'
      flavor = BUILD_FLAVOR == "release" ? BUILD_FLAVOR.colorize.green : BUILD_FLAVOR.colorize.yellow
      str << "Build: " << flavor << '\n'
      str << "Crystal: " << Crystal::VERSION.colorize.light_blue << '\n'
      str << "Shards:".colorize.bold << '\n'
      RUNTIME_DEPENDENCY_VERSIONS.each do |(dep, dep_version)|
        str << "  " << dep.colorize.cyan << ": " << dep_version
        if note = RUNTIME_DEPENDENCY_FORK_NOTES[dep]?
          str << note.colorize.dim
        end
        str << '\n'
      end
    end.chomp('\n')
  end

  # `krikri --build-details`: this binary's build provenance as one
  # compact JSON line - version, commit, build flavor, requested linkage,
  # TLS backend, compiler identity and the extra flags it was built with.
  # build.sh reads it back on the next run to decide whether bin/ was
  # built the way the new run asks for (the deprecated .build-stamp's
  # job), and anything auditing a deployed binary can read it without
  # parsing --version prose. Field names are load-bearing: build.sh's
  # detail_field extracts them by exact "key":"value" match.
  def self.build_details_json : String
    {
      "version"      => VERSION,
      "commit"       => BUILD_COMMIT,
      "flavor"       => BUILD_FLAVOR,
      "linkage"      => BUILD_LINKAGE,
      "tls"          => BUILD_TLS_BACKEND,
      "crystal"      => Crystal::VERSION,
      "compiler_tag" => BUILD_COMPILER_TAG,
      "extra_flags"  => BUILD_EXTRA_FLAGS,
    }.to_json
  end
end
