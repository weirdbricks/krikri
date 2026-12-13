describe "divergence corpus" do
  it "replays 2386-synehan-os-update-include-parse-error" do
    expected, actual, report = divergence_transcripts(2386, "synehan-os-update-include-parse-error")
    assert_equal(expected, actual, report)
  end
end
