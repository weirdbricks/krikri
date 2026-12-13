describe "divergence corpus" do
  it "replays 2087-buluma-zabbix-repository-rpm-key-verify-key-fingerprints" do
    expected, actual, report = divergence_transcripts(2087, "buluma-zabbix-repository-rpm-key-verify-key-fingerprints")
    assert_equal(expected, actual, report)
  end
end
