require "../minitest_helper"
require "../../src/krikri/plugin_helpers/deb822_repository_content"

# Real bug found via a proactive scope-cut audit: most DEB822 keys
# (trusted/enabled/allow_insecure/allow_downgrade_to_insecure/
# allow_weak/pdiffs/by_hash/check_date/check_valid_until/languages/
# targets/date_max_future) were entirely unimplemented, and the fields
# that WERE implemented were written in a fixed order that didn't match
# Ansible's own field ordering at all.
describe Krikri::PluginHelpers::Deb822RepositoryContent do
  describe ".render" do
    it "sorts fields alphabetically by the underlying param name, matching Ansible's own repo: output byte-for-byte" do
      # This exact fixture/expected-output pair was captured directly
      # from a `ansible-playbook -vvv --check` run's own `repo:`
      # return value against the identical params - not derived from
      # source alone.
      fields = {
        "allow_insecure"  => "no",
        "components"      => "main",
        "date_max_future" => "86400",
        "enabled"         => "yes",
        "languages"       => "en",
        "name"            => "krikri-playbook-spec-test",
        "pdiffs"          => "no",
        "suites"          => "stable",
        "targets"         => "deb",
        "trusted"         => "yes",
        "types"           => "deb",
        "uris"            => "https://example.com/repo",
      }

      Krikri::PluginHelpers::Deb822RepositoryContent.render(fields).must_equal(
        "Allow-Insecure: no\n" \
        "Components: main\n" \
        "Date-Max-Future: 86400\n" \
        "Enabled: yes\n" \
        "Languages: en\n" \
        "X-Repolib-Name: krikri-playbook-spec-test\n" \
        "Pdiffs: no\n" \
        "Suites: stable\n" \
        "Targets: deb\n" \
        "Trusted: yes\n" \
        "Types: deb\n" \
        "URIs: https://example.com/repo\n"
      )
    end

    it "omits fields not given, without leaving gaps" do
      fields = {"types" => "deb", "uris" => "https://example.com/repo", "suites" => "stable", "name" => "x"}

      Krikri::PluginHelpers::Deb822RepositoryContent.render(fields).must_equal(
        "X-Repolib-Name: x\nSuites: stable\nTypes: deb\nURIs: https://example.com/repo\n"
      )
    end

    # python-debian's Deb822.dump writes "Field:" with no trailing space
    # when the value is empty or itself starts with a newline (a folded
    # multi-line block) - the shape a local key path / fingerprint never
    # needs but an empty signed_by: and the inline key do.
    it "leaves no trailing space after the colon for an empty or newline-led value" do
      fields = {
        "name"      => "empty-and-folded",
        "signed_by" => "",
        "suites"    => "\n    -----BEGIN PGP PUBLIC KEY BLOCK-----\n    .",
      }

      Krikri::PluginHelpers::Deb822RepositoryContent.render(fields).must_equal(
        "X-Repolib-Name: empty-and-folded\n" \
        "Signed-By:\n" \
        "Suites:\n    -----BEGIN PGP PUBLIC KEY BLOCK-----\n    .\n"
      )
    end
  end
end
