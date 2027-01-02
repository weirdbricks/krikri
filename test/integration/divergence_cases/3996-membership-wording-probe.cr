describe "divergence corpus" do
  it "replays 3996-membership-wording-probe" do
    expected, actual, report = divergence_transcripts(3996, "membership-wording-probe")
    assert_equal(expected, actual, report)
  end
end
