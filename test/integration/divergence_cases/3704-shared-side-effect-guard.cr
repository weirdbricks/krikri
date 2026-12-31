describe "divergence corpus" do
  it "replays 3704-shared-side-effect-guard" do
    expected, actual, report = divergence_transcripts(3704, "shared-side-effect-guard")
    assert_equal(expected, actual, report)
  end
end
