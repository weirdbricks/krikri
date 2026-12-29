describe "divergence corpus" do
  it "replays 3625-float-tag-validation" do
    expected, actual, report = divergence_transcripts(3625, "float-tag-validation")
    assert_equal(expected, actual, report)
  end
end
