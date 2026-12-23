describe "divergence corpus" do
  it "replays 3248-inline-conditional-name-warning" do
    expected, actual, report = divergence_transcripts(3248, "inline-conditional-name-warning")
    assert_equal(expected, actual, report)
  end
end
