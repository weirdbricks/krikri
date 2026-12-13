describe "divergence corpus" do
  it "replays 2511-diodonfrost-ssh-hardening-version-test-template" do
    expected, actual, report = divergence_transcripts(2511, "diodonfrost-ssh-hardening-version-test-template")
    assert_equal(expected, actual, report)
  end
end
