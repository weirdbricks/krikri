require "json"

module Krikri
  module PluginHelpers
    # PodmanImage - pure logic for the podman_image plugin: image
    # reference construction (the Ansible module's name/tag combination)
    # and creds argument building. Split out so this logic is
    # unit-spec-able (execution needs a real podman host).
    module PodmanImage
      # podman_image.py declares `tag=dict(type="str", default="latest")`, so
      # AnsibleModule hands the module a tag even when the task names a bare
      # image: `grafana/grafana` reaches podman, the "Pulled image" action and
      # every failure message as `grafana/grafana:latest` (issue #2415 - the
      # failed pull's message had dropped the tag).
      DEFAULT_TAG = "latest"

      alias Reference = NamedTuple(name: String, tag: String, image_name: String)

      # The module's own name/tag resolution (ImageManager.__init__ via
      # parse_repository_tag): a tag or digest the NAME carries overrides the
      # tag param, and the tag param falls back to the argument spec's
      # default. Returns the repository name the module ends up with
      # (`self.name`, which absent()'s "Removed image ..." action prints) plus
      # the full reference every podman invocation and message uses.
      def self.split_reference(name : String, tag : String?) : Reference
        repository, name_tag = parse_repository_tag(name)
        effective_tag = name_tag || tag || DEFAULT_TAG
        delimiter = effective_tag.includes?("sha256") ? "@" : ":"
        {name: repository, tag: effective_tag, image_name: "#{repository}#{delimiter}#{effective_tag}"}
      end

      # podman_image.py's parse_repository_tag: the last "@" always splits (a
      # digest), the last ":" only when what follows it is not a registry-port
      # path element (`localhost:5000/foo` is a bare name).
      private def self.parse_repository_tag(repo_name : String) : Tuple(String, String?)
        repository, separator, suffix = repo_name.rpartition('@')
        return {repository, suffix} unless separator.empty?
        repository, separator, suffix = repo_name.rpartition(':')
        return {repository, suffix} if !separator.empty? && !suffix.includes?('/')
        {repo_name, nil}
      end

      # podman_image.py push_image()'s destination formatting: an explicit
      # transport rewrites the dest (`docker://...`, `ostree:<name>@...`,
      # `<transport>:...`, `docker-daemon:<dest>:latest` when the dest carries
      # no tag), otherwise a bare `org/repo` dest gets the image name appended
      # so `dest: quay.io/acme` pushes `quay.io/acme/<image>`. *dest* is nil
      # when the option was not given (the image reference is the destination
      # then); an explicit empty string is NOT nil here - the module's own
      # "Destination must be a full URL ..." guard rejects it.
      def self.push_destination(name : String, image_name : String, dest : String?, transport : String?) : String
        destination = dest.nil? ? image_name : dest
        if transport && !transport.empty?
          case transport
          when "docker"
            "docker://#{destination}"
          when "ostree"
            "ostree:#{name}@#{destination}"
          when "docker-daemon"
            destination.includes?(':') ? "docker-daemon:#{destination}" : "docker-daemon:#{destination}:latest"
          else
            "#{transport}:#{destination}"
          end
        else
          trimmed = destination.rstrip('/')
          # dest is a repository with an org name only (`quay.io/acme`).
          if !destination.includes?(':') && !destination.includes?('@') && trimmed.split('/').size == 2
            "#{trimmed}/#{image_name}"
          else
            destination
          end
        end
      end
    end
  end
end
