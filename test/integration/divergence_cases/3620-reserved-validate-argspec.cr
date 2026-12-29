describe "divergence corpus" do
  it "replays 3620-reserved-validate-argspec" do
    expected, actual, report = divergence_transcripts(3620, "reserved-validate-argspec")
    assert_equal(expected, actual, report)
  end
end
