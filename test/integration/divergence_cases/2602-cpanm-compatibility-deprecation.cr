describe "divergence corpus" do
  it "replays 2602-cpanm-compatibility-deprecation" do
    expected, actual, report = divergence_transcripts(2602, "cpanm-compatibility-deprecation")
    assert_equal(expected, actual, report)
  end
end
