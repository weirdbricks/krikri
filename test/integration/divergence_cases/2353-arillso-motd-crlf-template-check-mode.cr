describe "divergence corpus" do
  it "replays 2353-arillso-motd-crlf-template-check-mode" do
    expected, actual, report = divergence_transcripts(2353, "arillso-motd-crlf-template-check-mode")
    assert_equal(expected, actual, report)
  end
end
