describe "divergence corpus" do
  it "replays 3616-facts-vs-host-vars" do
    expected, actual, report = divergence_transcripts(3616, "facts-vs-host-vars")
    assert_equal(expected, actual, report)
  end
end
