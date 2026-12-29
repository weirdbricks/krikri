describe "divergence corpus" do
  it "replays 3614-cond-plugin-cause-chains" do
    expected, actual, report = divergence_transcripts(3614, "cond-plugin-cause-chains")
    assert_equal(expected, actual, report)
  end
end
