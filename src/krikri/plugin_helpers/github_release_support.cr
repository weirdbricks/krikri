require "json"

module Krikri
  module PluginHelpers
    # Pure-logic support layer for the krikri.github_release_install
    # extension module (weirdbricks/krikri#3790; design doc
    # /home/labros/git_work/DRA_plugin.md §4 Parameters/Layout/Behavior
    # contract and §8 resolved decisions): wildcard asset matching, tag
    # validation + v-spelling, the schema-versioned JSON idempotency
    # record, and the default install_dir derivation.
    #
    # Pure by design: no networking, no archive code, no BasePlugin
    # dependency. The plugin layer turns these outcomes into its own
    # failures and result shapes (design doc §4: the asset pattern must
    # match exactly one asset - 0 or >1 matches fail with the candidate
    # list; §8 decision 1: the record carries repo, symlink, install
    # root, canonical tag, asset name, asset URL, checksum and effective
    # binary member).
    module GithubReleaseSupport
      # Bumped whenever the on-disk record shape changes; a record whose
      # schema field differs is treated as absent (design doc §4 behavior
      # contract: "a small schema-versioned JSON file").
      SCHEMA_VERSION = 1

      # Record file name inside <install_dir>/<tag>/ - the state=absent
      # scan finds records by this name under <install_dir>/*/ (design
      # doc §4 Layout, state=absent). Hidden so it does not clutter the
      # version dir.
      RECORD_BASENAME = ".krikri_record.json"

      # Wildcard matcher for asset patterns: '*' matches any run of
      # characters (including none), '?' matches exactly one character,
      # every other character is literal (design doc §4 Parameters
      # (asset): "wildcard pattern (*, ?)").
      def self.fnmatch(pattern : String, name : String) : Bool
        fnmatch_here(pattern, name)
      end

      private def self.fnmatch_here(pattern : String, name : String) : Bool
        return name.empty? if pattern.empty?
        case pattern[0]
        when '*'
          # Backtracking: try every split of the name against the rest of
          # the pattern; a '*' may match an empty run, so idx starts at 0.
          idx = 0
          while idx <= name.size
            return true if fnmatch_here(pattern[1..], name[idx..])
            idx += 1
          end
          false
        when '?'
          !name.empty? && fnmatch_here(pattern[1..], name[1..])
        else
          !name.empty? && name[0] == pattern[0] &&
            fnmatch_here(pattern[1..], name[1..])
        end
      end

      # Outcome of matching an asset pattern against the release's asset
      # list (design doc §4 Parameters (asset): "Must match exactly one
      # asset: 0 or >1 matches fail with the candidate list"). matches
      # keeps the input order, so failure messages are deterministic.
      struct AssetSelection
        enum Outcome
          Unique
          ZeroMatches
          ManyMatches
        end

        getter outcome : Outcome
        getter matches : Array(String)

        def initialize(@outcome : Outcome, @matches : Array(String))
        end

        def unique? : Bool
          outcome.unique?
        end

        # The single matched asset name when Unique, else nil.
        def match : String?
          matches.first? if unique?
        end
      end

      # Matches pattern against every asset name and reports which of the
      # three design-doc outcomes holds. dra's first-match ordering is
      # deliberately NOT used (design doc §4: "determinism beats
      # convenience") - the caller fails on ZeroMatches/ManyMatches with
      # matches as the candidate list.
      def self.select_asset(pattern : String, names : Array(String)) : AssetSelection
        matches = names.select { |name| fnmatch(pattern, name) }
        outcome = case matches.size
                  when 1 then AssetSelection::Outcome::Unique
                  when 0 then AssetSelection::Outcome::ZeroMatches
                  else        AssetSelection::Outcome::ManyMatches
                  end
        AssetSelection.new(outcome, matches)
      end

      # Design doc §4 (security validation): tags are interpolated into a
      # filesystem path (they name <install_dir>/<tag>/ and the record),
      # so reject any tag containing '/', '\0', or a '.'/'..' path
      # segment.
      def self.valid_tag?(tag : String) : Bool
        return false if tag.includes?('/')
        return false if tag.includes?('\u{0}')
        tag.split('/').none? { |segment| segment == "." || segment == ".." }
      end

      # Design doc §4 Parameters (tag): the user's tag is URL-encoded
      # into GET /releases/tags/{tag} and, on 404, retried once with the
      # opposite v-spelling "when the value matches v?\d..." (stated
      # explicitly, not "never guessed"). Returns the flipped spelling;
      # tags that do not look like v + digits come back unchanged.
      def self.opposite_v_tag(tag : String) : String
        if tag.matches?(/^v\d/)
          tag[1..]
        elsif tag.matches?(/^\d/)
          "v#{tag}"
        else
          tag
        end
      end

      # One idempotency record (design doc §8 decision 1): repo, symlink
      # path, install root, canonical tag, asset name, asset URL,
      # checksum (null when the play omitted it) and the effective
      # binary member (null for raw-binary assets - design doc §4
      # Parameters (binary)). schema is fixed to SCHEMA_VERSION; the
      # plugin never writes another version.
      struct InstallRecord
        getter schema : Int32
        getter repo : String
        getter symlink : String
        getter install_root : String
        getter tag : String
        getter asset : String
        getter asset_url : String
        getter checksum : String?
        getter binary : String?

        def initialize(@repo : String, @symlink : String, @install_root : String,
                       @tag : String, @asset : String, @asset_url : String,
                       @checksum : String?, @binary : String?)
          @schema = SCHEMA_VERSION
        end
      end

      # The record lives inside the versioned dir, not next to the
      # symlink (design doc §4 behavior contract / §8 decision 1).
      def self.record_path(install_root : String, tag : String) : String
        File.join(install_root, tag, RECORD_BASENAME)
      end

      # Design doc §4 (behavior contract): the record is written
      # atomically inside <install_dir>/<tag>/ - a temp file next to the
      # target, then rename over it (same directory, so the rename is
      # atomic on POSIX and leaves no temp file behind). The caller
      # mkdir_p's the tag dir first (design doc §4 Layout, directory
      # creation).
      def self.write_record(path : String, record : InstallRecord) : Nil
        tmp = "#{path}.tmp.#{Process.pid}"
        File.write(tmp, record_to_json(record))
        File.rename(tmp, path)
      end

      private def self.record_to_json(record : InstallRecord) : String
        String.build do |io|
          JSON.build(io) do |json|
            json.object do
              json.field "schema", record.schema
              json.field "repo", record.repo
              json.field "symlink", record.symlink
              json.field "install_root", record.install_root
              json.field "tag", record.tag
              json.field "asset", record.asset
              json.field "asset_url", record.asset_url
              json.field "checksum", record.checksum
              json.field "binary", record.binary
            end
          end
        end
      end

      # Design doc §4 (trust rule): a malformed record is treated as
      # absent - read returns nil rather than raising, so a corrupt
      # sidecar forces a reinstall instead of failing the play.
      def self.read_record(path : String) : InstallRecord?
        record_from_json(JSON.parse(File.read(path)))
      rescue JSON::ParseException | File::Error | IO::Error
        nil
      end

      # Keys a well-formed record must hold as Strings (design doc §4
      # behavior contract / §8 decision 1: the record carries repo,
      # symlink, install root, canonical tag, asset name, asset URL).
      private STRING_KEYS = ["repo", "symlink", "install_root", "tag", "asset", "asset_url"]

      # Keys that must hold a String or JSON null (checksum is null when
      # the play omitted it; binary is null for raw-binary assets).
      private NULLABLE_KEYS = ["checksum", "binary"]

      private def self.record_from_json(json : JSON::Any) : InstallRecord?
        obj = json.as_h?
        return nil unless obj && well_formed?(obj)

        InstallRecord.new(
          repo: obj["repo"].as_s,
          symlink: obj["symlink"].as_s,
          install_root: obj["install_root"].as_s,
          tag: obj["tag"].as_s,
          asset: obj["asset"].as_s,
          asset_url: obj["asset_url"].as_s,
          checksum: nullable_string(obj, "checksum"),
          binary: nullable_string(obj, "binary"),
        )
      end

      private def self.well_formed?(obj : Hash(String, JSON::Any)) : Bool
        return false unless obj["schema"]?.try(&.as_i?) == SCHEMA_VERSION
        return false unless STRING_KEYS.all? { |key| !obj[key]?.try(&.as_s?).nil? }
        NULLABLE_KEYS.all? do |key|
          any = obj[key]?
          next false if any.nil?
          raw = any.raw
          raw.is_a?(String) || raw.nil?
        end
      end

      private def self.nullable_string(obj : Hash(String, JSON::Any), key : String) : String?
        obj[key]?.try &.as_s?
      end

      # Design doc §4 (trust rule): the record is honored only if every
      # recorded field still matches the play's params - repo, symlink,
      # install root, canonical tag, checksum and binary are compared
      # literally, and the play's asset value is a PATTERN matched
      # locally with fnmatch against the recorded asset name (preserving
      # the zero-network fast path). The symlink-resolution trust rule
      # (the link still resolves to the recorded real path) is a
      # filesystem check the plugin layer performs.
      def self.record_matches_params?(record : InstallRecord, repo : String,
                                      symlink : String, install_root : String,
                                      tag : String, asset_pattern : String,
                                      checksum : String?, binary : String?) : Bool
        record.repo == repo &&
          record.symlink == symlink &&
          record.install_root == install_root &&
          record.tag == tag &&
          record.checksum == checksum &&
          record.binary == binary &&
          fnmatch(asset_pattern, record.asset)
      end

      # Design doc §4 Parameters (install_dir): defaults to
      # /opt/<symlink basename> when the param is omitted - derived from
      # the symlink name, NOT the asset name (which embeds the version
      # and would break the versioned layout on upgrades).
      def self.default_install_dir(symlink : String) : String
        "/opt/#{File.basename(symlink)}"
      end
    end
  end
end
