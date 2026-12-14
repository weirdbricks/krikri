describe "divergence corpus" do
  it "replays 2836-action-unresolve-wording" do
    expected, actual, report = divergence_transcripts(2836, "action-unresolve-wording")
    assert_equal(expected, actual, report)
  end
end
