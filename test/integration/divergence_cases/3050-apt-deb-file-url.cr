describe "divergence corpus" do
  it "replays 3050-apt-deb-file-url" do
    expected, actual, report = divergence_transcripts(3050, "apt-deb-file-url")
    assert_equal(expected, actual, report)
  end
end
