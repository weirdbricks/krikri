describe "divergence corpus" do
  it "replays 2711-yaml-inline-host-vars" do
    expected, actual, report = divergence_transcripts(2711, "yaml-inline-host-vars")
    assert_equal(expected, actual, report)
  end
end
