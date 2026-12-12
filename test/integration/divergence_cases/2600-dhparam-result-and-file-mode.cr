describe "divergence corpus" do
  it "replays 2600-dhparam-result-and-file-mode" do
    expected, actual, report = divergence_transcripts(2600, "dhparam-result-and-file-mode")
    assert_equal(expected, actual, report)
  end
end
