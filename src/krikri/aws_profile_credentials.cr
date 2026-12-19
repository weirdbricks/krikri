require "json"
require "openssl"
require "http/client"
require "uri"
require "./shell"
require "./plugin_helpers/tls_backend"

module Krikri
  # AWS shared config/credentials-file profile resolution for the natively
  # implemented amazon.aws lookups (see AwsSecretLookup) - the piece the
  # plugin binaries get for free from botocore (issue #2460): a profile
  # named by the lookup's aws_profile option or the AWS_PROFILE environment
  # resolves through ~/.aws/config ([profile x]) and ~/.aws/credentials
  # ([x]), including SSO profiles whose role credentials come from the
  # token cache under ~/.aws/sso/cache plus the portal federation call.
  #
  # The provider order and the error texts mirror botocore's credential
  # chain (SSO -> shared static keys -> credential_process ->
  # credential_source=Environment), so the lookup fails with the same
  # messages ansible shows when a profile cannot produce credentials.
  module AwsProfileCredentials
    class Error < Exception
    end

    record Credentials, access_key : String, secret_key : String, session_token : String?

    # botocore's UnauthorizedSSOTokenError text, caught by the collection
    # lookup's generic BotoCoreError handler like every other resolution
    # failure.
    SSO_TOKEN_EXPIRED = "The SSO session associated with this profile has expired or is " \
                        "otherwise invalid. To refresh this SSO session run aws sso login " \
                        "with the corresponding profile."

    # Spec seam: the SSO token cache defaults to ~/.aws/sso/cache (botocore
    # hardcodes it; there is no environment override), so the specs pin the
    # directory instead of touching the runner's real HOME.
    class_property sso_cache_dir_override : String? = nil

    # The profile's merged [profile x]/[x] sections, or nil when the name is
    # in neither file. An explicitly requested profile that does not exist is
    # botocore's ProfileNotFound, surfaced by the collection's connect
    # wrapper without the lookup's own "Failed to retrieve secret: " prefix.
    def self.profile_config(name : String, explicit : Bool) : Hash(String, String)?
      merged = merge_profile_sections(name)
      if merged.nil? && explicit
        raise Error.new("Couldn't connect to AWS: The config profile (#{name}) could not be found")
      end
      merged
    end

    # First provider that yields credentials - botocore's
    # ProfileProviderBuilder order (sso, shared credentials, process,
    # credential_source), minus the providers that need AWS infrastructure
    # (web identity, EC2/ECS metadata) which cannot succeed on a controller.
    def self.resolve(config : Hash(String, String)) : Credentials?
      sso_credentials(config) || static_credentials(config) ||
        process_credentials(config) || environment_credentials(config)
    end

    private def self.home_dir : String
      ENV["HOME"]? || "/"
    end

    private def self.config_file : String
      override = ENV["AWS_CONFIG_FILE"]?
      return override unless override.nil? || override.empty?
      File.join(home_dir, ".aws", "config")
    end

    private def self.credentials_file : String
      override = ENV["AWS_SHARED_CREDENTIALS_FILE"]?
      return override unless override.nil? || override.empty?
      File.join(home_dir, ".aws", "credentials")
    end

    private def self.sso_cache_dir : String
      @@sso_cache_dir_override || File.join(home_dir, ".aws", "sso", "cache")
    end

    # botocore's config-layout rules: the shared credentials file names a
    # profile plainly, the config file prefixes it with "profile " (except
    # the default), and a key present in both files keeps the credentials
    # file's value.
    private def self.merge_profile_sections(name : String) : Hash(String, String)?
      config_sections = read_ini(config_file)
      config_section = name == "default" ? config_sections[name]? : nil
      config_section ||= config_sections["profile #{name}"]?
      credentials_section = read_ini(credentials_file)[name]?
      return nil if config_section.nil? && credentials_section.nil?
      merged = {} of String => String
      config_section.try { |section| merged.merge!(section) }
      credentials_section.try { |section| merged.merge!(section) }
      merged
    end

    private def self.sso_session_sections : Hash(String, Hash(String, String))
      sessions = {} of String => Hash(String, String)
      read_ini(config_file).each do |section, values|
        sessions[section.lchop("sso-session ").strip] = values if section.starts_with?("sso-session ")
      end
      sessions
    end

    # Minimal INI reader for the AWS shared config layout: [section] headers,
    # key = value lines, #/; comments. botocore's configparser is laxer, but
    # every construct outside this shape is outside what ansible profiles use.
    private def self.read_ini(path : String) : Hash(String, Hash(String, String))
      sections = {} of String => Hash(String, String)
      return sections unless File.file?(path)
      current : Hash(String, String)? = nil
      File.each_line(path) do |line|
        text = line.strip
        next if text.empty? || text.starts_with?('#') || text.starts_with?(';')
        if text.starts_with?('[') && text.ends_with?(']')
          current = {} of String => String
          sections[text[1..-2].strip] = current
        elsif (section = current) && (equals = text.index('='))
          key = text[0...equals].strip
          section[key] = text[(equals + 1)..].strip unless key.empty?
        end
      end
      sections
    end

    private def self.static_credentials(config : Hash(String, String)) : Credentials?
      access_key = config["aws_access_key_id"]?
      secret_key = config["aws_secret_access_key"]?
      return nil if access_key.nil? || access_key.empty? || secret_key.nil? || secret_key.empty?
      Credentials.new(access_key, secret_key, blankable(config["aws_session_token"]?))
    end

    private def self.environment_credentials(config : Hash(String, String)) : Credentials?
      return nil unless config["credential_source"]? == "Environment"
      access_key = ENV["AWS_ACCESS_KEY_ID"]?
      secret_key = ENV["AWS_SECRET_ACCESS_KEY"]?
      return nil if access_key.nil? || access_key.empty? || secret_key.nil? || secret_key.empty?
      Credentials.new(access_key, secret_key, blankable(ENV["AWS_SESSION_TOKEN"]?))
    end

    private def self.process_credentials(config : Hash(String, String)) : Credentials?
      command = config["credential_process"]?
      return nil if command.nil? || command.empty?
      args = Shell.shlex_split(command)
      return nil if args.empty?
      output = IO::Memory.new
      status = Process.run(args.first, args[1..], output: output,
        error: Process::Redirect::Close)
      unless status.success?
        raise Error.new("Error while retrieving credentials from credential_process " \
                        "process: #{output.to_s.strip}")
      end
      parsed = JSON.parse(output.to_s)
      access_key = parsed["AccessKeyId"]?.try(&.as_s?)
      secret_key = parsed["SecretAccessKey"]?.try(&.as_s?)
      if access_key.nil? || access_key.empty? || secret_key.nil? || secret_key.empty?
        raise Error.new("Credentials returned by credential_process did not include " \
                        "AccessKeyId or SecretAccessKey")
      end
      Credentials.new(access_key, secret_key, parsed["SessionToken"]?.try(&.as_s?))
    rescue ex : File::NotFoundError | IO::Error | JSON::ParseException
      raise Error.new("Error while retrieving credentials from credential_process " \
                      "process: #{ex.message}")
    end

    # The SSO provider: [profile x]'s inline sso_start_url/sso_region (the
    # legacy layout) or its sso_session reference into a [sso-session y]
    # section. The role credentials come from the token cache keyed by the
    # session name when one is set, otherwise by the start URL (botocore's
    # SSOTokenLoader), plus the portal's federation call.
    private def self.sso_credentials(config : Hash(String, String)) : Credentials?
      return nil if config["sso_account_id"]?.nil? || config["sso_role_name"]?.nil?

      session_name = config["sso_session"]?
      cache_key_name : String
      source : Hash(String, String)
      if session_name
        session = sso_session_sections[session_name]?
        if session.nil?
          raise Error.new("Failed to retrieve secret: The specified sso-session does not " \
                          "exist: \"#{session_name}\"")
        end
        cache_key_name = session_name
        source = session
      else
        cache_key_name = config["sso_start_url"]? || ""
        source = config
      end

      missing = ["sso_start_url", "sso_region"].select do |key|
        value = source[key]?
        value.nil? || value.empty?
      end
      unless missing.empty?
        raise Error.new("Failed to retrieve secret: The profile is configured to use SSO " \
                        "but is missing required configuration: #{missing.join(", ")}")
      end
      start_url = source["sso_start_url"]?
      sso_region = source["sso_region"]?
      account_id = config["sso_account_id"]?
      role_name = config["sso_role_name"]?
      return nil if start_url.nil? || sso_region.nil? || account_id.nil? || role_name.nil?

      token = load_sso_token(start_url, cache_key_name)
      federation_credentials(sso_region, account_id, role_name, token)
    end

    # The cache miss/invalid texts are SSOTokenLoadError's (a BotoCoreError,
    # so the collection lookup wraps them with its own "Failed to retrieve
    # secret: " prefix); the expired-token text is raised locally exactly
    # like botocore's refresh check, without a network call.
    private def self.load_sso_token(start_url : String, cache_key_name : String) : String
      path = File.join(sso_cache_dir, "#{OpenSSL::Digest::SHA1.hexdigest(cache_key_name)}.json")
      unless File.file?(path)
        raise Error.new("Failed to retrieve secret: Error loading SSO Token: " \
                        "Token for #{cache_key_name} does not exist")
      end
      token = JSON.parse(File.read(path))
      access_token = token["accessToken"]?.try(&.as_s?)
      expires_at_text = token["expiresAt"]?.try(&.as_s?)
      if access_token.nil? || access_token.empty? || expires_at_text.nil?
        raise Error.new("Failed to retrieve secret: Error loading SSO Token: " \
                        "Token for #{start_url} is invalid")
      end
      expires_at = Time::Format::ISO_8601_DATE_TIME.parse(expires_at_text)
      if expires_at <= Time.utc
        raise Error.new("Failed to retrieve secret: #{SSO_TOKEN_EXPIRED}")
      end
      access_token
    rescue Time::Format::Error
      raise Error.new("Failed to retrieve secret: Error loading SSO Token: " \
                      "Token for #{start_url} is invalid")
    end

    # portal.sso.<region>.amazonaws.com/federation/credentials with the cached
    # access token as the bearer - get_role_credentials' wire shape.
    private def self.federation_credentials(sso_region : String,
                                            account_id : String, role_name : String,
                                            token : String) : Credentials
      uri = URI.parse("https://portal.sso.#{sso_region}.amazonaws.com/federation/credentials")
      uri.query = URI::Params.encode({"account_id" => account_id, "role_name" => role_name})
      headers = HTTP::Headers{"x-amz-sso_bearer_token" => token}
      begin
        response = TLSBackend.client(uri).get(uri.request_target, headers: headers)
      rescue ex : Socket::Error | IO::Error | URI::Error
        raise Error.new("Failed to retrieve secret: Could not connect to the endpoint URL: " \
                        "\"#{uri}\" (#{ex.message})")
      end
      begin
        parsed = JSON.parse(response.body.empty? ? "{}" : response.body)
      rescue ex : JSON::ParseException
        raise Error.new("Failed to retrieve secret: #{ex.message}")
      end
      if response.status.ok?
        begin
          credentials = parsed["roleCredentials"]
          Credentials.new(credentials["accessKeyId"].as_s, credentials["secretAccessKey"].as_s,
            credentials["sessionToken"]?.try(&.as_s?))
        rescue ex : KeyError | TypeCastError
          raise Error.new("Failed to retrieve secret: #{ex.message}")
        end
      elsif sso_error_code(parsed) == "UnauthorizedException"
        raise Error.new("Failed to retrieve secret: #{SSO_TOKEN_EXPIRED}")
      else
        raise Error.new("An error occurred (#{sso_error_code(parsed)}) when calling the " \
                        "GetRoleCredentials operation: #{sso_error_message(parsed)}")
      end
    end

    private def self.sso_error_code(parsed : JSON::Any) : String
      parsed["__type"]?.try(&.as_s?).try { |type_text| type_text.split('#').last } ||
        parsed["code"]?.try(&.as_s?) || ""
    end

    private def self.sso_error_message(parsed : JSON::Any) : String
      parsed["message"]?.try(&.as_s?) || parsed["Message"]?.try(&.as_s?) || ""
    end

    private def self.blankable(value : String?) : String?
      value.nil? || value.empty? ? nil : value
    end
  end
end
