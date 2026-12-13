describe "divergence corpus" do
  it "replays 2711-inline-host-vars" do
    expected, actual, report = divergence_transcripts(2711, "inline-host-vars")
    assert_equal(expected, actual, report)
  end
end
