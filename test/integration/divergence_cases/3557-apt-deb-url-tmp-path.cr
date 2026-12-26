describe "divergence corpus" do
  it "replays 3557-apt-deb-url-tmp-path" do
    expected, actual, report = divergence_transcripts(3557, "apt-deb-url-tmp-path")
    assert_equal(expected, actual, report)
  end
end
