describe "divergence corpus" do
  it "replays 2652-lineinfile-check-mode-created-diff" do
    expected, actual, report = divergence_transcripts(2652, "lineinfile-check-mode-created-diff")
    assert_equal(expected, actual, report)
  end
end
