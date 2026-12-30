describe "divergence corpus" do
  it "replays 3746-file-symbolic-x-directory" do
    expected, actual, report = divergence_transcripts(3746, "file-symbolic-x-directory")
    assert_equal(expected, actual, report)
  end
end
