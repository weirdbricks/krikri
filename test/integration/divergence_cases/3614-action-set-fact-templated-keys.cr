describe "divergence corpus" do
  it "replays 3614-action-set-fact-templated-keys" do
    expected, actual, report = divergence_transcripts(3614, "action-set-fact-templated-keys")
    assert_equal(expected, actual, report)
  end
end
