describe "divergence corpus" do
  it "replays 3219-apt-deb-odd-ar-padding" do
    expected, actual, report = divergence_transcripts(3219, "apt-deb-odd-ar-padding")
    assert_equal(expected, actual, report)
  end
end
