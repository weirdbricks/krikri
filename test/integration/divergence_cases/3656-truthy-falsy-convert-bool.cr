describe "divergence corpus" do
  it "replays 3656-truthy-falsy-convert-bool" do
    expected, actual, report = divergence_transcripts(3656, "truthy-falsy-convert-bool")
    assert_equal(expected, actual, report)
  end
end
