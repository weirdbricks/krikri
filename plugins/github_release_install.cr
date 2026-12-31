#!/usr/bin/env crystal

require "json"
require "file_utils"
require "uri"
require "../src/krikri/base_plugin"
require "../src/krikri/plugin_helpers/file_attrs"
require "../src/krikri/plugin_helpers/http_download"
require "../src/krikri/plugin_helpers/checksum"
require "../src/krikri/plugin_helpers/github_api"
require "../src/krikri/plugin_helpers/github_release_support"
require "../src/krikri/plugin_helpers/release_extract"

module Krikri
  # github_release_install plugin - installs a binary from a GitHub
  # release in one idempotent task, collapsing the common 4-task
  # get_url + file + unarchive + file(symlink) dance into a single
  # module call (issue #3790).
  #
  # This is a krikri EXTENSION, not an Ansible module: the name
  # `github_release_install` is verified unused by ansible-core,
  # community.general and the Galaxy namespaces this engine tracks
  # (community.general.github_release only RESOLVES a release/asset
  # URL - it does not download, unpack or install), so the module is
  # registered under a bare name no real Ansible module uses and can
  # never shadow one. `krikri.github_release_install` is accepted as
  # its FQCN (MODULE_ALIASES); `ansible.builtin.github_release_install`
  # is deliberately NOT (see plugins/json_file.cr's precedent, issue
  # #1835).
  #
  # Attribution (design doc /home/labros/git_work/DRA_plugin.md §3):
  # the asset wildcard-selection semantics (`*`/`?`, exactly-one-asset
  # rule) and the pinned-tag `v`-prefix 404 retry are ported from
  # devmatteini/dra (https://github.com/devmatteini/dra, MIT,
  # Copyright (c) 2021 - present Cosimo Matteini) as a Rust->Crystal
  # translation - minus dra's first-match ordering (this module fails
  # on 0 or >1 asset matches instead, determinism over convenience).
  # The full MIT text lives in NOTICE. Checksum verification, the
  # schema-versioned idempotency record, the check mode/diff output and
  # the install/symlink/absent flow are krikri-original.
  class GithubReleaseInstallPlugin < BasePlugin
    include PluginHelpers::FileAttrs

    # Every option the module accepts; anything else is rejected the way
    # an Ansible module rejects an unknown argument (json_file's
    # precedent - there is no generated argument spec for extensions).
    SUPPORTED_PARAMS = %w[
      repo symlink asset tag install_dir checksum binary github_token
      prerelease timeout state mode owner group
    ]

    # Deterministic registered-result key order (json_file's
    # SUCCESS_KEY_ORDER convention): the standard head, then this
    # module's own fields, then failed.
    SUCCESS_KEY_ORDER = %w[changed diff msg repo tag asset symlink install_dir binary failed]

    # Design doc §4 (timeout): HTTPDownload's 10s default is too short
    # for release assets; the param defaults to 120s and must be a
    # positive integer (0 would trip HTTPDownload's non-blocking probe
    # gate).
    DEFAULT_TIMEOUT_SECONDS = 120

    # The literal tag that forces latest resolution even though a repo
    # could (pathologically) carry a tag named "latest" - design doc
    # §4: omit OR "latest" resolves via /releases/latest.
    LATEST_TAG = "latest"

    # A validated task: everything the flow needs, resolved from the
    # param hash before any network or filesystem work.
    private record Request,
      repo : String,
      owner : String,
      name : String,
      symlink : String,
      install_dir : String,
      asset_pattern : String,
      tag : String,
      latest : Bool,
      prerelease : Bool,
      state : String,
      check_mode : Bool,
      timeout : Int32,
      checksum_param : String?,
      checksum_spec : PluginHelpers::Checksum::Spec?,
      binary_param : String?,
      token : String?

    def execute : PluginResult
      request = build_request
      return request if request.is_a?(PluginResult)
      request.state == "absent" ? remove_install(request) : install(request)
    end

    private def build_request : Request | PluginResult
      unsupported = unsupported_params
      unless unsupported.empty?
        return failure("Unsupported parameters for (github_release_install) module: #{unsupported.join(", ")}. " \
                       "Supported parameters include: #{SUPPORTED_PARAMS.join(", ")}.")
      end

      repo = repo_param
      return repo if repo.is_a?(PluginResult)

      symlink = symlink_param
      return symlink if symlink.is_a?(PluginResult)

      asset = asset_pattern_param
      return asset if asset.is_a?(PluginResult)

      tag = tag_param
      return tag if tag.is_a?(PluginResult)

      install_dir = install_dir_param(symlink)
      return install_dir if install_dir.is_a?(PluginResult)

      checksum_param = normalized_checksum
      checksum_spec = parse_checksum_param(checksum_param)
      return checksum_spec if checksum_spec.is_a?(PluginResult)

      binary_param = binary_member_param
      return binary_param if binary_param.is_a?(PluginResult)

      timeout = timeout_param
      return timeout if timeout.is_a?(PluginResult)

      state = state_param(@params["state"]?)
      return state if state.is_a?(PluginResult)

      token = token_param

      Request.new(
        repo: repo.as(String),
        owner: repo.as(String).split('/').first,
        name: repo.as(String).split('/').last,
        symlink: symlink,
        install_dir: install_dir,
        asset_pattern: asset,
        tag: tag,
        latest: latest_mode?(tag),
        prerelease: true?(@params["prerelease"]?),
        state: state.as(String),
        check_mode: true?(@params["_ansible_check_mode"]?),
        timeout: timeout.as(Int32),
        checksum_param: checksum_param,
        checksum_spec: checksum_spec,
        binary_param: binary_param.as(String?),
        token: token
      )
    end

    # expand_tilde + the absolute-path requirement shared by symlink:
    # and install_dir: (design doc §4 Layout - both name filesystem
    # locations the module creates under).
    private def absolute_path(value : String, param : String) : String | PluginResult
      path = expand_tilde(value)
      unless path.starts_with?('/')
        return failure("#{param} must be an absolute path: #{path}")
      end
      path
    end

    # symlink: required, absolute (design doc §4 Layout).
    private def symlink_param : String | PluginResult
      raw = @params["symlink"]?
      return failure("missing required parameter: symlink") unless raw
      absolute_path(raw, "symlink")
    end

    # Parse the checksum param up front so a malformed one fails before
    # any network call (get_url's own fail_json points sit before the
    # download); the URL form is resolved against the asset URL once the
    # asset is on disk.
    private def parse_checksum_param(raw : String?) : PluginHelpers::Checksum::Spec? | PluginResult
      return nil unless raw
      begin
        PluginHelpers::Checksum.parse(raw)
      rescue ex : PluginHelpers::Checksum::InvalidFormatError
        failure(ex.message || "The checksum format is invalid")
      end
    end

    # asset: required, non-empty wildcard pattern.
    private def asset_pattern_param : String | PluginResult
      asset = @params["asset"]?
      return failure("missing required parameter: asset") unless asset
      asset = asset.strip
      return failure("asset pattern must not be empty") if asset.empty?
      asset
    end

    # checksum: stripped; empty -> nil (absent).
    private def normalized_checksum : String?
      raw = @params["checksum"]?
      return nil unless raw
      raw = raw.strip
      raw.empty? ? nil : raw
    end

    # `repo:` is owner/name; the segments are URL-encoded when they
    # reach the API paths (the tag is encoded inside
    # GithubApi.release_by_tag_path itself).
    private def repo_param : String | PluginResult
      repo = @params["repo"]?
      return failure("missing required parameter: repo") unless repo
      repo = repo.strip
      parts = repo.split('/')
      # '?'/'#' would reshape the API URL, '.'/'..' are not repository
      # names; the path builders encode the segments too (second layer).
      bad_part = parts.any? do |part|
        part.empty? || part.includes?('\0') || part.includes?(' ') ||
          part.includes?('?') || part.includes?('#') || part == "." || part == ".."
      end
      if parts.size != 2 || bad_part
        return failure("repo must be owner/name: #{repo}")
      end
      repo
    end

    # Design doc §4 (tag): omit, empty or the literal "latest" resolve
    # via /releases/latest; anything else is a pinned tag. A pinned tag
    # is validated as a filesystem path segment up front (it reaches
    # the fast-path record scan and, via its v-flip spelling, the API
    # URL); the canonical tag from the API is validated again before
    # it names a directory.
    private def tag_param : String | PluginResult
      tag = @params["tag"]?
      return "" unless tag
      tag = tag.strip
      return "" if tag.empty? || tag == LATEST_TAG
      unless PluginHelpers::GithubReleaseSupport.valid_tag?(tag)
        return failure("invalid tag '#{tag}': tags must be single path segments (no '/', NUL or '.'/'..' segments)")
      end
      tag
    end

    private def latest_mode?(tag : String) : Bool
      tag.empty? || tag == LATEST_TAG
    end

    # Design doc §4 (binary): the archive member path, normalized through
    # the extraction helper's one shared form (empty and "." components
    # collapse, leading "./" comes off); only the basename is ever
    # written; '.'/'..' and absolute paths are rejected. nil means
    # "default": the member whose basename matches the symlink's (design
    # doc §6).
    private def binary_member_param : String? | PluginResult
      raw = @params["binary"]?
      return nil unless raw
      raw = raw.strip
      return nil if raw.empty?
      if raw.starts_with?('/')
        return failure("binary must be a path inside the archive, not an absolute path: #{raw}")
      end
      begin
        PluginHelpers::ReleaseExtract.normalize_member_path(raw)
      rescue PluginHelpers::ReleaseExtract::UnsafeMemberError
        failure("invalid binary member path: #{raw}")
      end
    end

    # Design doc §4 (timeout): a positive integer number of seconds.
    # The wire is strings-only, but an unquoted JSON literal can arrive
    # natively (BasePlugin#non_string_param), so both shapes parse. An
    # explicit null (or empty) means "unset" -> the default.
    private def timeout_param : Int32 | PluginResult
      return DEFAULT_TIMEOUT_SECONDS if explicit_null_param?("timeout")
      raw = @params["timeout"]?
      return DEFAULT_TIMEOUT_SECONDS unless raw && !raw.empty?
      seconds = if native = non_string_param("timeout")
                  native.as_i?
                else
                  raw.to_i?
                end
      unless seconds && seconds > 0
        return failure("timeout must be a positive integer (seconds): #{raw}")
      end
      seconds
    end

    # An explicit JSON null (BasePlugin demotes it to "" and records it in
    # @null_params) or an empty value means "unset" for params with a
    # documented default - not an invalid value.
    private def optional_param(name : String) : String?
      return nil if explicit_null_param?(name)
      value = @params[name]?
      value.nil? || value.empty? ? nil : value
    end

    # github_token: an empty value means "no token" - a bare
    # "Authorization: Bearer " header must never go out on the download.
    private def token_param : String?
      raw = @params["github_token"]?
      raw.nil? || raw.empty? ? nil : raw
    end

    # install_dir: omitted/null -> /opt/<symlink basename> (design doc
    # §4); given -> must be absolute.
    private def install_dir_param(symlink : String) : String | PluginResult
      raw = optional_param("install_dir")
      return PluginHelpers::GithubReleaseSupport.default_install_dir(symlink) unless raw
      absolute_path(raw, "install_dir")
    end

    private def state_param(raw : String?) : String | PluginResult
      return "present" unless raw
      return raw if raw.in?("present", "absent")
      failure("invalid state: #{raw} (expected present or absent)")
    end

    private def unsupported_params : Array(String)
      @params.keys.reject do |key|
        key.starts_with?('_') || SUPPORTED_PARAMS.includes?(key)
      end
    end

    private def failure(message : String) : PluginResult
      PluginResult.new(changed: false, failed: true, msg: message)
    end

    # ------------------------------------------------------------------
    # present
    # ------------------------------------------------------------------

    private def install(request : Request) : PluginResult
      # Pinned-tag fast path: a record whose canonical tag is the user's
      # spelling (or its v-flip) and whose trust rule holds skips the
      # network entirely (design doc §4 fast path).
      unless request.latest
        if converged = fast_path(request, request.tag)
          return converged
        end
      end

      release = resolve_release(request)
      return release if release.is_a?(PluginResult)

      selection = select_asset(request, release)
      return selection if selection.is_a?(PluginResult)
      asset_name, asset_url = selection.as({String, String})

      canonical = release.as(JSON::Any)["tag_name"].as_s
      unless PluginHelpers::GithubReleaseSupport.valid_tag?(canonical)
        return failure("invalid release tag '#{canonical}': tags must be single path segments " \
                       "(no '/', NUL or '.'/'..' segments) - cannot name a versioned install dir")
      end

      install_resolved(request, canonical, asset_name, asset_url)
    end

    # Post-resolution: the converged-record check (latest mode always
    # re-resolves, then compares against the record exactly like the
    # fast path does - design doc §4), the regular-file guard, the
    # check-mode cut, then download -> checksum -> content probe ->
    # placement. The staged asset is deleted on EVERY path after the
    # download (a checksum mismatch or an ambiguous member is a common
    # failure mode; leaking asset-sized temp files as root would not do).
    private def install_resolved(request : Request, canonical : String, asset_name : String,
                                 asset_url : String) : PluginResult
      if converged = record_converged?(request, canonical)
        return converged
      end

      # The regular-file guard is a purely local check (design doc §4:
      # never clobber) - run it before any download or filesystem write,
      # so a blocked path wastes nothing and leaves no orphan versioned
      # dir behind.
      if File.exists?(request.symlink) && !File.symlink?(request.symlink)
        return symlink_blocked_failure(request.symlink)
      end

      return check_mode_result(request, canonical, asset_name) if request.check_mode

      staged = stage_download(request, asset_url)
      return staged if staged.is_a?(PluginResult)

      begin
        verify = verify_checksum(request, staged, asset_url)
        return verify if verify.is_a?(PluginResult)

        selected = plan_install(request, staged)
        return selected if selected.is_a?(PluginResult)

        place_install(request, canonical, asset_name, asset_url, staged, selected)
      ensure
        File.delete(staged) if File.exists?(staged)
      end
    end

    private def symlink_blocked_failure(symlink : String) : PluginResult
      failure("#{symlink} exists and is not a symlink - remove it; " \
              "github_release_install never replaces a real file")
    end

    # The record the versioned dir holds for this canonical tag, when
    # it exists and its trust rule holds (design doc §4/§8).
    private def record_converged?(request : Request, canonical : String) : PluginResult?
      record = PluginHelpers::GithubReleaseSupport.read_record(
        PluginHelpers::GithubReleaseSupport.record_path(request.install_dir, canonical))
      return nil unless record
      return nil unless record_trusted?(request, record, canonical)
      finish_unchanged(request, canonical, record)
    end

    # The pinned-tag zero-HTTP fast path. Returns nil when no trusted
    # record exists (fall through to the API), the converged result
    # otherwise. Design doc §4: FileAttrs still reconciles attribute
    # drift on the fast path - drift is changed: true.
    private def fast_path(request : Request, pinned_tag : String) : PluginResult? | Nil
      candidates = [pinned_tag]
      flipped = PluginHelpers::GithubReleaseSupport.opposite_v_tag(pinned_tag)
      candidates << flipped if flipped != pinned_tag

      candidates.each do |candidate|
        record = PluginHelpers::GithubReleaseSupport.read_record(
          PluginHelpers::GithubReleaseSupport.record_path(request.install_dir, candidate))
        next unless record
        next unless record.tag == candidate
        next unless record_trusted?(request, record, candidate)
        return finish_unchanged(request, candidate, record)
      end
      nil
    end

    # The trust rule (design doc §4/§8): the symlink still resolves to
    # the recorded real path (a dangling/broken link invalidates the
    # record), and every recorded field matches the play - the asset
    # param is a PATTERN matched locally with fnmatch against the
    # recorded asset name (preserving the zero-network fast path), the
    # binary param compares against the record's effective member with
    # the omitted-param default rule (basename == symlink basename).
    private def record_trusted?(request : Request, record : PluginHelpers::GithubReleaseSupport::InstallRecord,
                                canonical_tag : String) : Bool
      real = recorded_real_path(request, record, canonical_tag)
      return false unless symlink_resolves_to?(request.symlink, real)

      play_binary = request.binary_param
      member = record.binary
      binary_ok = if play_binary
                    member == play_binary
                  elsif member.nil?
                    true
                  else
                    File.basename(member) == File.basename(request.symlink)
                  end
      return false unless binary_ok

      # record_matches_params? re-checks repo/symlink/install_root/tag/
      # checksum literally and fnmatches the asset pattern; the binary
      # argument is fed the already-compared value so its literal field
      # check cannot contradict the rule above.
      PluginHelpers::GithubReleaseSupport.record_matches_params?(
        record, request.repo, request.symlink, request.install_dir, canonical_tag,
        request.asset_pattern, request.checksum_param, play_binary || record.binary
      )
    end

    private def recorded_real_path(request : Request, record : PluginHelpers::GithubReleaseSupport::InstallRecord,
                                   canonical_tag : String) : String
      member = record.binary
      name = member ? File.basename(member) : File.basename(request.symlink)
      File.join(request.install_dir, canonical_tag, name)
    end

    private def symlink_resolves_to?(symlink : String, real : String) : Bool
      return false unless File.symlink?(symlink)
      return false unless File.readlink(symlink) == real
      File.exists?(real)
    end

    private def finish_unchanged(request : Request, canonical_tag : String,
                                 record : PluginHelpers::GithubReleaseSupport::InstallRecord) : PluginResult
      real = recorded_real_path(request, record, canonical_tag)
      attrs = apply_all_attrs(request, File.join(request.install_dir, canonical_tag), real,
        check_mode: request.check_mode)
      return attrs if attrs.is_a?(PluginResult)

      member = record.binary
      binary_name = member ? File.basename(member) : File.basename(request.symlink)
      success_result(request, canonical_tag, record.asset, binary_name,
        changed: attrs,
        before_tag: record.tag,
        msg: if attrs
          request.check_mode ? "would update attributes for #{request.repo}@#{canonical_tag}" : "updated attributes for #{request.repo}@#{canonical_tag}"
        else
          "ok"
        end)
    end

    # ------------------------------------------------------------------
    # release resolution + asset selection
    # ------------------------------------------------------------------

    # Design doc §4/§5 call set: /releases/latest (or /releases?per_page=
    # 100 in prerelease mode), /releases/tags/{tag} with one v-prefix-
    # spelling retry on 404. Drafts are never installed: a pinned
    # lookup returning draft:true is rejected, and the prerelease page
    # walk takes the newest non-draft release with at least one asset.
    private def resolve_release(request : Request) : JSON::Any | PluginResult
      release = if request.latest && request.prerelease
                  resolve_prerelease_page(request)
                elsif request.latest
                  resolve_latest(request)
                else
                  api_get_with_v_retry(request)
                end
      return release if release.is_a?(PluginResult)

      json = release.as(JSON::Any)
      tag_name = json["tag_name"]?.try(&.as_s?)
      return failure("GitHub API response for #{request.repo} has no tag_name") unless tag_name
      if json["draft"]?.try(&.as_bool?) == true
        return failure("release #{tag_name} of #{request.repo} is a draft - drafts are never installed")
      end
      json
    end

    private def resolve_latest(request : Request) : JSON::Any | PluginResult
      response = github_get(request, PluginHelpers::GithubApi.latest_release_path(request.owner, request.name))
      return response if response.is_a?(PluginResult)
      surface = api_failure(request, "", response.as(GithubApiResponse))
      return surface if surface
      response.as(GithubApiResponse).json
    end

    private def api_get_with_v_retry(request : Request) : JSON::Any | PluginResult
      tag = request.tag
      response = github_get(request, PluginHelpers::GithubApi.release_by_tag_path(request.owner, request.name, tag))
      return response if response.is_a?(PluginResult)

      # Design doc §4 (tag): on 404 retry ONCE with the opposite v
      # spelling when the tag looks like `v` + digits.
      if response.as(GithubApiResponse).status_code == 404
        flipped = PluginHelpers::GithubReleaseSupport.opposite_v_tag(tag)
        if flipped != tag && PluginHelpers::GithubReleaseSupport.valid_tag?(flipped)
          retry_response = github_get(request,
            PluginHelpers::GithubApi.release_by_tag_path(request.owner, request.name, flipped))
          return retry_response if retry_response.is_a?(PluginResult)
          response = retry_response
        end
      end

      surface = api_failure(request, tag, response.as(GithubApiResponse))
      return surface if surface
      response.as(GithubApiResponse).json
    end

    private def resolve_prerelease_page(request : Request) : JSON::Any | PluginResult
      response = github_get(request, PluginHelpers::GithubApi.releases_path(request.owner, request.name))
      return response if response.is_a?(PluginResult)
      surface = api_failure(request, "", response.as(GithubApiResponse))
      return surface if surface

      releases = response.as(GithubApiResponse).json.as_a?
      return failure("GitHub API response for #{request.repo} is not a release list") unless releases

      # The list endpoint answers in created_at-descending order; take
      # the newest non-draft release with at least one asset (design
      # doc §4 prerelease: prereleases allowed, drafts never).
      releases.each do |candidate|
        next if candidate["draft"]?.try(&.as_bool?) == true
        assets = candidate["assets"]?.try(&.as_a?)
        next unless assets && !assets.empty?
        return candidate
      end
      failure("no non-draft release with at least one asset in the first " \
              "#{PluginHelpers::GithubApi::RELEASES_PER_PAGE} releases of #{request.repo}")
    end

    private alias GithubApiResponse = PluginHelpers::GithubApi::Response

    private def github_get(request : Request, path : String) : GithubApiResponse | PluginResult
      http_proxy, https_proxy, no_proxy = proxy_settings
      begin
        PluginHelpers::GithubApi.get(
          api_base(request), path,
          token: request.token,
          http_proxy: http_proxy, https_proxy: https_proxy, no_proxy: no_proxy
        )
      rescue ex : PluginHelpers::GithubApi::Error
        # The helper's message never contains the token.
        return failure("GitHub API request failed: #{ex.message}")
      end
    end

    # nil when the response is a 2xx, otherwise the failure result:
    # 404 names repo + tag; 403/429 surface the rate-limit fields and
    # GitHub's error JSON message (design doc §5).
    private def api_failure(request : Request, tag : String, response : GithubApiResponse) : PluginResult?
      return nil if response.success?
      failure(String.build do |msg|
        msg << "GitHub API request failed for #{request.repo}"
        msg << " (tag #{tag})" unless tag.empty?
        msg << ": HTTP #{response.status_code}"
        if remaining = response.headers["x-ratelimit-remaining"]?
          msg << "; rate-limit remaining: #{remaining}"
        end
        if reset = response.headers["x-ratelimit-reset"]?
          msg << "; rate-limit reset: #{reset}"
        end
        if retry_after = response.headers["retry-after"]?
          msg << "; retry after: #{retry_after}"
        end
        if body_message = parse_github_error(response.body)
          msg << ": #{body_message}"
        end
      end)
    end

    private def parse_github_error(body : String) : String?
      parsed = JSON.parse(body) rescue return nil
      parsed["message"]?.try(&.as_s?)
    end

    private def select_asset(request : Request, release : JSON::Any) : {String, String} | PluginResult
      assets = release["assets"]?.try(&.as_a?)
      names = assets ? assets.compact_map { |asset| asset["name"]?.try(&.as_s?) } : [] of String
      selection = PluginHelpers::GithubReleaseSupport.select_asset(request.asset_pattern, names)
      if selection.unique?
        name = selection.match
        unless name
          return failure("asset pattern '#{request.asset_pattern}' selected an asset with no name")
        end
        asset = (assets || [] of JSON::Any).find { |entry| entry["name"]?.try(&.as_s?) == name }
        url = asset.try &.["browser_download_url"]?.try(&.as_s?)
        return failure("asset #{name} of #{request.repo} has no browser_download_url") unless url
        {name, url}
      elsif selection.outcome == PluginHelpers::GithubReleaseSupport::AssetSelection::Outcome::ZeroMatches
        failure("asset pattern '#{request.asset_pattern}' matched no assets of #{request.repo}; " \
                "available: #{names.empty? ? "(none)" : names.join(", ")}")
      else
        failure("asset pattern '#{request.asset_pattern}' matched #{selection.matches.size} assets of #{request.repo} " \
                "(exactly one match is required): #{selection.matches.join(", ")}")
      end
    end

    private def api_base(request : Request) : String
      @params["_api_base"]? || PluginHelpers::GithubApi::DEFAULT_API_BASE
    end

    # get_url's proxy pattern (design doc §5): the task environment:
    # overlay wins over the target's own env, both spellings count.
    private def proxy_settings : {String?, String?, String?}
      overlay = env_overlay
      {proxy_setting("http_proxy", overlay), proxy_setting("https_proxy", overlay), proxy_setting("no_proxy", overlay)}
    end

    private def env_overlay : Hash(String, String)
      raw = @params["_environment"]?
      return Hash(String, String).new unless raw
      Hash(String, String).from_json(raw)
    rescue
      Hash(String, String).new
    end

    private def proxy_setting(name : String, overlay : Hash(String, String)) : String?
      overlay[name]? || overlay[name.upcase]? || ENV[name]? || ENV[name.upcase]?
    end

    # ------------------------------------------------------------------
    # download + checksum + extraction
    # ------------------------------------------------------------------

    # Stages the asset into a temp file the caller cleans up. The
    # Bearer token rides the FIRST hop only (unredirected-headers):
    # browser_download_url 302s to objects.githubusercontent.com and
    # the hop must not carry it (design doc §5). The token is never
    # echoed in errors.
    private def stage_download(request : Request, asset_url : String) : String | PluginResult
      staged = File.join(Dir.tempdir, "krikri_gri_asset_#{Process.pid}_#{Random.rand(1_000_000)}")
      headers = HTTP::Headers{"User-Agent" => PluginHelpers::GithubApi::USER_AGENT}
      unredirected = [] of String
      if token = request.token
        headers["Authorization"] = "Bearer #{token}"
        unredirected << "Authorization"
      end
      http_proxy, https_proxy, no_proxy = proxy_settings
      timeout = request.timeout.seconds
      begin
        PluginHelpers::HTTPDownload.download_with_info(asset_url, staged,
          PluginHelpers::HTTPDownload::Options.new(
            connect_timeout: timeout,
            read_timeout: timeout,
            headers: headers,
            unredirected_headers: unredirected,
            http_proxy: http_proxy,
            https_proxy: https_proxy,
            no_proxy: no_proxy
          ))
      rescue ex : PluginHelpers::HTTPDownload::FetchError
        File.delete(staged) if File.exists?(staged)
        return failure("failed to download asset #{PluginHelpers::UrlMask.mask(asset_url)}: #{ex.message}")
      rescue ex
        File.delete(staged) if File.exists?(staged)
        return failure("failed to download asset #{PluginHelpers::UrlMask.mask(asset_url)}: #{ex.message}")
      end
      staged
    end

    # Verifies the DOWNLOADED ASSET BYTES (design doc §8 decision 2)
    # before any extraction. The checksum param grammar is get_url's
    # (PluginHelpers::Checksum): "<algo>:<hex>" or "<algo>:<url>".
    # file:// checksum URLs are not supported in v1 - the downloader
    # below only fetches http(s), so a file: URL fails as a fetch error.
    private def verify_checksum(request : Request, staged : String, asset_url : String) : PluginResult?
      spec = request.checksum_spec
      return nil unless spec

      expected = spec.hex
      if expected.nil?
        begin
          expected = PluginHelpers::Checksum.resolve(spec, asset_url) do |url, dest|
            download_plain(url, dest, request)
          end
        rescue ex : PluginHelpers::Checksum::Error
          return failure(ex.message || "failed to resolve the checksum URL")
        end
      end

      begin
        actual = native_checksum(staged, spec.algorithm)
      rescue ex : UnknownHashAlgorithmError
        if ex.message == SHAKE_HEXDIGEST_ERROR
          return PluginResult.module_crash(SHAKE_HEXDIGEST_ERROR)
        end
        return failure(ex.message || "unknown checksum algorithm")
      end

      return nil if actual == expected
      failure("The checksum for #{staged} did not match #{expected}; it was #{actual}.")
    end

    # Plain (tokenless) download used for checksum-file URLs.
    private def download_plain(url : String, dest : String, request : Request) : Nil
      http_proxy, https_proxy, no_proxy = proxy_settings
      timeout = request.timeout.seconds
      PluginHelpers::HTTPDownload.download(url, dest,
        PluginHelpers::HTTPDownload::Options.new(
          connect_timeout: timeout,
          read_timeout: timeout,
          headers: HTTP::Headers{"User-Agent" => PluginHelpers::GithubApi::USER_AGENT},
          http_proxy: http_proxy,
          https_proxy: https_proxy,
          no_proxy: no_proxy
        ))
    end

    # Content probe (design doc §5): parsing IS the detection - a raw
    # binary misnamed *.gz/*.zip fails both probes and installs as a
    # raw file; a tar-family/zip archive goes through member selection
    # and extraction. Returns the selected member path (normalized
    # archive-stored name), or nil for a raw binary.
    private def plan_install(request : Request, staged : String) : String? | PluginResult
      members = begin
        PluginHelpers::ReleaseExtract.list_members(staged)
      rescue PluginHelpers::ReleaseExtract::NotAnArchiveError
        nil
      end
      return nil unless members

      file_members = members.reject { |name| name.ends_with?('/') }
      target = request.binary_param
      matches = if target
                  file_members.select { |name| normalize_member(name) == target }
                else
                  basename = File.basename(request.symlink)
                  file_members.select { |name| File.basename(normalize_member(name)) == basename }
                end

      if matches.empty?
        label = target ? "binary '#{target}'" : "a member named '#{File.basename(request.symlink)}'"
        candidates = file_members.empty? ? "(archive has no file members)" : file_members.join(", ")
        return failure("archive contains no #{label}; candidates: #{candidates}")
      end
      if matches.size > 1
        return failure("archive member selection is ambiguous for #{request.binary_param ? "binary '#{request.binary_param}'" : "basename '#{File.basename(request.symlink)}'"} (exactly one match is required): #{matches.join(", ")}")
      end
      normalize_member(matches.first)
    end

    # The one shared normalized member-name form: selection and the
    # extraction must compare through one function, so a stored name like
    # "a/./b" cannot match one shape and extract under the other.
    # list_members is NOT validated - a hostile name in the listing must
    # not crash the selection pass; extract() is the enforcement point and
    # fails cleanly on it.
    private def normalize_member(name : String) : String
      PluginHelpers::ReleaseExtract.normalize_member_path(name)
    rescue PluginHelpers::ReleaseExtract::UnsafeMemberError
      name
    end

    # ------------------------------------------------------------------
    # placement
    # ------------------------------------------------------------------

    # Lays the real binary down inside the versioned dir, reconciles
    # attributes, repoints the symlink and writes the record (design doc
    # §4 Layout). Staging files are cleaned up whatever happens.
    private def place_install(request : Request, canonical : String, asset_name : String,
                              asset_url : String, staged : String, selected_member : String?) : PluginResult
      tag_dir = File.join(request.install_dir, canonical)
      # The diff's before side is what the symlink resolves to NOW - the
      # same-tag record is not the before tag on an upgrade (design doc
      # §4: tag before/after; unset shows "-").
      before_tag = current_installed_tag(request)

      extract_dir = File.join(Dir.tempdir, "krikri_gri_extract_#{Process.pid}_#{Random.rand(1_000_000)}")
      begin
        member = selected_member
        final_name = member ? File.basename(member) : File.basename(request.symlink)
        final_path = File.join(tag_dir, final_name)

        source = staged
        if member
          extracted = begin
            PluginHelpers::ReleaseExtract.extract(staged, extract_dir)
          rescue ex : PluginHelpers::ReleaseExtract::UnsafeMemberError
            return failure(ex.message || "unsafe archive member")
          end
          rel = extracted.find { |path| normalize_member(path) == member }
          return failure("extracted archive has no member '#{member}'") unless rel
          source = File.join(extract_dir, rel)
        end

        # The dirs are created only AFTER the archive fully extracted:
        # a hostile or broken archive must not leave an empty versioned
        # dir (or a partial tree) behind.
        created_tag_dir = ensure_dirs(request, tag_dir)

        # Atomic placement: copy into the versioned dir under a temp
        # name, then rename over the target (same directory, so the
        # rename is atomic on POSIX).
        tmp_final = "#{final_path}.tmp.#{Process.pid}"
        File.delete(tmp_final) if File.exists?(tmp_final)
        File.copy(source, tmp_final)
        File.rename(tmp_final, final_path)

        attrs = apply_all_attrs(request, tag_dir, final_path, check_mode: false)
        if attrs.is_a?(PluginResult)
          FileUtils.rm_rf(tag_dir) if created_tag_dir
          return attrs
        end

        symlink_failure = create_symlink(request.symlink, final_path)
        if symlink_failure
          FileUtils.rm_rf(tag_dir) if created_tag_dir
          return symlink_failure
        end

        record = PluginHelpers::GithubReleaseSupport::InstallRecord.new(
          repo: request.repo,
          symlink: request.symlink,
          install_root: request.install_dir,
          tag: canonical,
          asset: asset_name,
          asset_url: asset_url,
          checksum: request.checksum_param,
          binary: selected_member
        )
        PluginHelpers::GithubReleaseSupport.write_record(
          PluginHelpers::GithubReleaseSupport.record_path(request.install_dir, canonical), record)

        success_result(request, canonical, asset_name, final_name,
          changed: true, before_tag: before_tag,
          msg: "installed #{request.repo}@#{canonical}")
      ensure
        # The staged asset is deleted by install_resolved's ensure (it
        # owns the whole download lifecycle); the extract tree here.
        FileUtils.rm_rf(extract_dir) if Dir.exists?(extract_dir)
      end
    end

    # install_dir, the versioned dir and the symlink's parent are
    # mkdir_p'd as needed (design doc §4 Directory creation). Returns
    # whether THIS call created the versioned dir (the failure cleanup
    # in place_install only removes what it created).
    private def ensure_dirs(request : Request, tag_dir : String) : Bool
      Dir.mkdir_p(request.install_dir)
      existed = Dir.exists?(tag_dir)
      Dir.mkdir_p(tag_dir)
      Dir.mkdir_p(File.dirname(request.symlink))
      !existed
    end

    # Attribute reconciliation (design doc §4 mode/owner/group + fast-
    # path drift): FileAttrs applies the params to the created dirs and
    # the real binary; when the mode param is not managed, the binary's
    # default 0755 is enforced (drift is a change). The symlink itself
    # is never chmodded - FileAttrs would follow it.
    private def apply_all_attrs(request : Request, tag_dir : String, real : String,
                                check_mode : Bool) : Bool | PluginResult
      changed = false
      [request.install_dir, tag_dir, File.dirname(request.symlink)].each do |path|
        next unless File.exists?(path)
        attrs_changed, failure = apply_file_attrs(path, check_mode)
        return failure if failure
        changed = true if attrs_changed
      end

      # The binary gets honest drift reporting even under --check (the
      # module's own 0755 default has no json_file-style precedent for
      # staying invisible): report the would-be change, apply nothing.
      if File.exists?(real)
        attrs_changed, failure = apply_file_attrs(real, check_mode, report_in_check_mode: true)
        return failure if failure
        changed = true if attrs_changed

        manage_mode = @params.has_key?("mode") && !explicit_null_param?("mode")
        unless manage_mode
          if (File.info(real).permissions.value & 0o777) != 0o755
            File.chmod(real, 0o755) unless check_mode
            changed = true
          end
        end
      end
      changed
    end

    # The symlink is ALWAYS a symlink into the versioned dir (design
    # doc §4): an existing symlink is repointed via temp-symlink +
    # rename (the upgrade path); a REGULAR FILE at the path is an
    # error, never a clobber.
    private def create_symlink(symlink : String, real : String) : PluginResult?
      # Second line of defense: install_resolved runs the same guard
      # before any download/write; this one covers the (tiny) window
      # between them.
      if File.exists?(symlink) && !File.symlink?(symlink)
        return symlink_blocked_failure(symlink)
      end
      tmp_link = "#{symlink}.tmp.#{Process.pid}"
      File.delete(tmp_link) if File.symlink?(tmp_link) || File.exists?(tmp_link)
      File.symlink(real, tmp_link)
      File.rename(tmp_link, symlink)
      nil
    end

    # Check mode (design doc §4): resolution happened (a 404/403 fails
    # exactly like a real run), nothing is downloaded, unpacked, linked
    # or recorded - and the run reports changed: true without checksum
    # verification.
    private def check_mode_result(request : Request, canonical : String, asset_name : String) : PluginResult
      result = PluginResult.new(
        changed: true,
        failed: false,
        msg: "would install #{request.repo}@#{canonical} (#{asset_name})",
        diff: tag_diff(current_installed_tag(request), canonical),
        key_order: SUCCESS_KEY_ORDER
      )
      fill_result_extras(result, request, canonical, asset_name, File.basename(request.symlink))
      result
    end

    private def success_result(request : Request, canonical : String, asset_name : String,
                               binary_name : String, changed : Bool, before_tag : String,
                               msg : String) : PluginResult
      result = PluginResult.new(
        changed: changed,
        failed: false,
        msg: msg,
        diff: tag_diff(before_tag, canonical),
        key_order: SUCCESS_KEY_ORDER
      )
      fill_result_extras(result, request, canonical, asset_name, binary_name)
      result
    end

    private def fill_result_extras(result : PluginResult, request : Request, canonical : String,
                                   asset_name : String, binary_name : String) : Nil
      result.extra["repo"] = JSON::Any.new(request.repo)
      result.extra["tag"] = JSON::Any.new(canonical)
      result.extra["asset"] = JSON::Any.new(asset_name)
      result.extra["symlink"] = JSON::Any.new(request.symlink)
      result.extra["install_dir"] = JSON::Any.new(request.install_dir)
      result.extra["binary"] = JSON::Any.new(binary_name)
    end

    # Diff: tag before/after only (design doc §4) - an unset tag shows
    # as "-". Only when _ansible_diff is set (json_file's pattern).
    private def tag_diff(before_tag : String, after_tag : String) : JSON::Any
      if @diff_mode
        generate_unified_diff("tag: #{before_tag}", "tag: #{after_tag}", "before", "after")
      else
        generate_unified_diff("", "", "before", "after")
      end
    end

    # ------------------------------------------------------------------
    # absent
    # ------------------------------------------------------------------

    # One module-owned versioned dir found by the absent record scan.
    private record OwnedDir, path : String, tag : String

    # The tag the symlink currently resolves to - the diff's before side
    # (design doc §4: tag before/after; unset shows "-"). The symlink is
    # what names the live version, including on an upgrade.
    private def current_installed_tag(request : Request) : String
      return "-" unless File.symlink?(request.symlink)
      dir = File.dirname(File.readlink(request.symlink))
      return "-" unless dir_under_install_dir?(request, dir)
      File.basename(dir)
    end

    private def dir_under_install_dir?(request : Request, dir : String) : Bool
      dir != request.install_dir && dir.starts_with?("#{request.install_dir}/")
    end

    # The record scan is the ownership proof (design doc §4, issue
    # #3790): every <install_dir>/*/ holding a record whose symlink +
    # install_root match this task - the current tag AND stale upgrade
    # leftovers, whether or not the symlink still resolves.
    private def owned_versioned_dirs(request : Request) : Array(OwnedDir)
      owned = [] of OwnedDir
      children = Dir.children(request.install_dir) rescue [] of String
      children.each do |child|
        dir = File.join(request.install_dir, child)
        next unless Dir.exists?(dir)
        record = PluginHelpers::GithubReleaseSupport.read_record(
          File.join(dir, PluginHelpers::GithubReleaseSupport::RECORD_BASENAME))
        next unless record
        next unless record.symlink == request.symlink && record.install_root == request.install_dir
        owned << OwnedDir.new(dir, record.tag)
      end
      owned
    end

    # The symlink's disposition for state=absent (design doc §4): a link
    # resolving into install_dir is removed together with its target dir
    # (record or not); a dangling link at the managed path is removed too
    # (the module created it); a link pointing elsewhere is not owned and
    # is left alone; a regular file/dir is never touched.
    private enum LinkState
      None
      Inside
      Dangling
      Outside
      Other
    end

    private record SymlinkDisposition, state : LinkState, target_dir : String?

    private def symlink_disposition(request : Request) : SymlinkDisposition
      unless File.symlink?(request.symlink)
        return SymlinkDisposition.new(
          File.exists?(request.symlink) ? LinkState::Other : LinkState::None, nil)
      end
      dir = File.dirname(File.readlink(request.symlink))
      if dir_under_install_dir?(request, dir)
        if Dir.exists?(dir)
          SymlinkDisposition.new(LinkState::Inside, dir)
        else
          SymlinkDisposition.new(LinkState::Dangling, nil)
        end
      else
        SymlinkDisposition.new(LinkState::Outside, nil)
      end
    end

    # state=absent is TOTAL and local-only: `tag:` is ignored and no
    # network happens. The record scan is the ownership proof for stale
    # upgrade leftovers; the symlink's own target dir goes with it even
    # without a record.
    private def remove_install(request : Request) : PluginResult
      check = request.check_mode
      disposition = symlink_disposition(request)
      owned = owned_versioned_dirs(request).sort_by!(&.tag)

      if (target_dir = disposition.target_dir) && !owned.any? { |entry| entry.path == target_dir }
        owned << OwnedDir.new(target_dir, File.basename(target_dir))
      end
      remove_link = disposition.state == LinkState::Inside || disposition.state == LinkState::Dangling

      unless check
        owned.each { |entry| FileUtils.rm_rf(entry.path) }
        File.delete(request.symlink) if remove_link
      end

      changed = !owned.empty? || remove_link
      msg = if changed
              verb = check ? "would remove" : "removed"
              "#{verb} #{request.symlink} and #{owned.size} versioned dir(s) under #{request.install_dir}"
            else
              "ok"
            end

      result = PluginResult.new(
        changed: changed,
        failed: false,
        msg: msg,
        diff: tag_diff(owned.first?.try(&.tag) || "-", "-"),
        key_order: SUCCESS_KEY_ORDER
      )
      result.extra["repo"] = JSON::Any.new(request.repo)
      result.extra["tag"] = JSON::Any.new("-")
      result.extra["asset"] = JSON::Any.new("-")
      result.extra["symlink"] = JSON::Any.new(request.symlink)
      result.extra["install_dir"] = JSON::Any.new(request.install_dir)
      result.extra["binary"] = JSON::Any.new("-")
      result
    end
  end
end

input = STDIN.gets_to_end
config = JSON.parse(input)
plugin = Krikri::GithubReleaseInstallPlugin.new(config)
plugin.run
