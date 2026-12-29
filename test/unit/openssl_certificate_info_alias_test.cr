require "../minitest_helper"
require "../../src/krikri/playbook_parser"

# openssl_certificate_info is x509_certificate_info's old name - the
# same deprecated-redirect rename story as openssl_certificate ->
# x509_certificate (community.crypto 1.0.0). Every spelling a real
# controller still resolves must land on the existing
# x509_certificate_info plugin binary. Found as a hard-stop in the
# ufz.zammad round (410129), which writes the bare spelling.
describe "openssl_certificate_info alias" do
  {% for spelling in ["openssl_certificate_info",
                      "ansible.builtin.openssl_certificate_info",
                      "ansible.legacy.openssl_certificate_info",
                      "community.crypto.openssl_certificate_info",
                      "community.general.openssl_certificate_info"] %}
    it "resolves {{spelling.id}} onto x509_certificate_info" do
      Krikri::PlaybookParser.resolve_module_name({{spelling}})
        .must_equal("community.crypto.x509_certificate_info")
    end
  {% end %}

  it "still resolves the canonical spelling" do
    Krikri::PlaybookParser.resolve_module_name("community.crypto.x509_certificate_info")
      .must_equal("community.crypto.x509_certificate_info")
  end

  it "refuses the bare canonical spelling like real (no builtin-runtime redirect, #3639)" do
    # Real 2.21.6 refuses the bare community.crypto canonical name outright -
    # its loader only reaches a collection from a bare name through a
    # builtin-runtime redirect, and x509_certificate_info has none there
    # (only the deprecated openssl_certificate_info spelling does).
    assert_raises_message(Krikri::UnresolvedModuleError,
      "couldn't resolve module/action 'x509_certificate_info'. " \
      "This often indicates a misspelling, missing collection, or incorrect module path.") do
      Krikri::PlaybookParser.parse_string(<<-YAML)
        - hosts: all
          tasks:
            - name: t
              x509_certificate_info:
                path: /tmp/x
        YAML
    end
  end
end
