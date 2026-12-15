describe "divergence corpus" do
  it "replays 2942-rmtree-child-entry-name" do
    expected, actual, report = divergence_transcripts(2942, "rmtree-child-entry-name")
    assert_equal(expected, actual, report)
  end
end
