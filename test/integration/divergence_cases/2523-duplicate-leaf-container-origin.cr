describe "divergence corpus" do
  it "replays 2523-duplicate-leaf-container-origin" do
    expected, actual, report = divergence_transcripts(2523, "duplicate-leaf-container-origin")
    assert_equal(expected, actual, report)
  end
end
