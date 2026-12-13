describe "divergence corpus" do
  it "replays 2541-zypper-alias-and-type-shapes" do
    expected, actual, report = divergence_transcripts(2541, "zypper-alias-and-type-shapes")
    assert_equal(expected, actual, report)
  end
end
