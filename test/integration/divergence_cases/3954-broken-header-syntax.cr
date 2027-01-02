describe "divergence corpus" do
  it "replays 3954-broken-header-syntax" do
    expected, actual, report = divergence_transcripts(3954, "broken-header-syntax")
    assert_equal(expected, actual, report)
  end
end
