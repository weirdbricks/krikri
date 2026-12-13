describe "divergence corpus" do
  it "replays 2711-group-depth" do
    expected, actual, report = divergence_transcripts(2711, "group-depth")
    assert_equal(expected, actual, report)
  end
end
