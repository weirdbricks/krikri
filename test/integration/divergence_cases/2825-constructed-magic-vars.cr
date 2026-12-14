describe "divergence corpus" do
  it "replays 2825-constructed-magic-vars" do
    expected, actual, report = divergence_transcripts(2825, "constructed-magic-vars")
    assert_equal(expected, actual, report)
  end
end
