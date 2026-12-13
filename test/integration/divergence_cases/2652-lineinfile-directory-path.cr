describe "divergence corpus" do
  it "replays 2652-lineinfile-directory-path" do
    expected, actual, report = divergence_transcripts(2652, "lineinfile-directory-path")
    assert_equal(expected, actual, report)
  end
end
