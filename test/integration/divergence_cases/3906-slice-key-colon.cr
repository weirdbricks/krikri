describe "divergence corpus" do
  it "replays 3906-slice-key-colon" do
    expected, actual, report = divergence_transcripts(3906, "slice-key-colon")
    assert_equal(expected, actual, report)
  end
end
