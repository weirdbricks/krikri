require "uri"
require "./http_download"
require "./fetch_tempfile"
require "./multiext_split"
require "../base_plugin"

module Krikri
  module PluginHelpers
    # RemoteRpmStaging - the step every RPM-family package manager module
    # performs BEFORE its transaction: a name containing '://' is fetched
    # by ansible itself, and the manager only ever sees a local path.
    #
    # Why this is one shared module: the staged name is observable output,
    # not an implementation detail. dnf names the file it refused in
    # "Public key for <file> is not installed" / "Package <file> is not
    # signed", so whatever name an engine hands dnf is what the task's
    # error text says. ansible's dnf/yum module stages through
    # module_utils/urls.py's fetch_file, whose name is
    # `_split_multiext(basename(url), count=2)`'s stem + 8 python tempfile
    # characters + its extension (e.g.
    # "oracle-instantclient-basic-linuxx64<rand8>.rpm"), and its
    # `package:` action plugin reaches the same module, so every RPM-family
    # entry point has to stage identically. Two copies of this logic had
    # already drifted: the dnf/yum plugins staged (issue #818's opaque
    # .krikri-playbook-rpm- prefix, then the missing stage for
    # `state: latest` in #876), while package: handed the bare URL to dnf
    # and surfaced the URL's own basename (issue #2468).
    module RemoteRpmStaging
      # Stages every remote RPM in *names*, yielding the same list with
      # each URL replaced by its local copy. Only the files this call
      # staged are removed afterwards; a caller's own local paths pass
      # through untouched.
      private def with_staged_remote_rpms(names : Array(String), &) : PluginResult
        staged = [] of String
        begin
          local_names = [] of String
          names.each do |name|
            unless remote_rpm_url?(name)
              local_names << name
              next
            end
            begin
              local_names << stage_remote_rpm(name.strip, staged)
            rescue ex
              return PluginResult.new(
                changed: false,
                failed: true,
                msg: "Failure downloading #{name}, #{remote_rpm_failure_detail(ex)}"
              )
            end
          end
          yield local_names
        ensure
          # Ansible deletes its fetched temp via add_cleanup_file at module
          # exit, so the staged RPM lives for the whole install and is only
          # removed here, after the transaction result is built.
          staged.each { |path| File.delete(path) rescue nil }
        end
      end

      private def remote_rpm_url?(name : String) : Bool
        stripped = name.strip
        stripped.starts_with?("http://") || stripped.starts_with?("https://") || stripped.starts_with?("ftp://")
      end

      # Fetch a remote RPM through the same HTTPDownload helper unarchive and
      # the apt deb: path use. The `.rpm` suffix matters: the local-file
      # branches of handle_install_local key off the name ending in `.rpm`.
      #
      # The staged name follows ansible's fetch_file
      # (module_utils/urls.py): prefix/suffix from
      # _split_multiext(basename(url), count=2) around an 8-character
      # random middle (tempfile.NamedTemporaryFile).
      private def stage_remote_rpm(url : String, staged : Array(String)) : String
        stem, ext = PluginHelpers::MultiextSplit.split(File.basename(URI.parse(url).path))
        path = PluginHelpers::FetchTempfile.create(stem, ext)
        staged << path
        PluginHelpers::HTTPDownload.download(url, path, remote_rpm_download_options)
        path
      end

      # ansible's fetch_url defaults (15s connect / 30s read, 5 redirects,
      # the ansible-httpget User-Agent), as in apt_deb_install.cr and unarchive.cr.
      # The proxy settings come from remote_rpm_proxy_env: fetch_url's
      # download goes through urllib's default ProxyHandler, which routes
      # through the module process's http_proxy/https_proxy env vars - the
      # env Ansible populates from the task's environment: keyword. Without
      # them a URL reachable only via a proxy fails the way issue #754 saw:
      # krikri downloads direct and dies on the origin's own error while
      # ansible fails (or succeeds) on the proxy's.
      private def remote_rpm_download_options : PluginHelpers::HTTPDownload::Options
        PluginHelpers::HTTPDownload::Options.new(
          connect_timeout: 15.seconds,
          read_timeout: 30.seconds,
          max_redirects: 5,
          headers: HTTP::Headers{"User-Agent" => "ansible-httpget"},
          http_proxy: remote_rpm_proxy_env("http_proxy"),
          https_proxy: remote_rpm_proxy_env("https_proxy"),
          no_proxy: remote_rpm_proxy_env("no_proxy"),
        )
      end

      # The module process's env as urllib's getproxies_environment sees
      # it: the ambient env, with the task's environment: overlay merged
      # on top (Ansible applies the overlay to the module process; the
      # overlay wins). Krikri's plugin process does not receive the
      # overlay in its own env (see LocalPluginDaemon's doc comment), so
      # it is read explicitly and layered over ENV. urllib lower-cases
      # every env name ending in _proxy, so the upper-case spellings count
      # on posix too.
      private def remote_rpm_proxy_env(key : String) : String?
        overlay = remote_rpm_env_overlay
        overlay[key]? || overlay[key.upcase]? || ENV[key]? || ENV[key.upcase]?
      end

      # The task's environment: overlay as a plain hash (empty when the
      # task set none or the blob is malformed - only specific keys are
      # read, so no key validation, unlike BasePlugin#task_environment).
      private def remote_rpm_env_overlay : Hash(String, String)
        raw = @params["_environment"]?
        return {} of String => String unless raw
        Hash(String, String).from_json(raw)
      rescue
        {} of String => String
      end

      # fetch_file interpolates fetch_url's info['msg'] verbatim, which is the
      # text HTTPDownload carries for UrlError, ConnectionFailure and HttpError.
      # A ContentCopy failure has no info['msg'] (fetch_url already returned),
      # so the exception's own reason is the closest honest detail.
      private def remote_rpm_failure_detail(ex : Exception) : String
        if ex.is_a?(PluginHelpers::HTTPDownload::FetchError)
          case ex.kind
          when .url_error?, .connection_failure?, .http_error?
            return ex.info_msg
          when .content_copy?
            return ex.reason unless ex.reason.empty?
          end
        end
        ex.message || ex.class.name
      end
    end
  end
end
