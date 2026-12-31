describe "divergence corpus" do
  it "replays 3665-vaulted-file-oserror" do
    expected, actual, report = divergence_transcripts(3665, "vaulted-file-oserror")
    assert_equal(expected, actual, report)
  end
end
