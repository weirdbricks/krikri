describe "divergence corpus" do
  it "replays 3942-chdir-eacces" do
    expected, actual, report = divergence_transcripts(3942, "chdir-eacces")
    assert_equal(expected, actual, report)
  end
end
