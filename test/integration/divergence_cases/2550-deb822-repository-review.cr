describe "divergence corpus" do
  it "replays 2550-deb822-repository-review" do
    expected, actual, report = divergence_transcripts(2550, "deb822-repository-review")
    assert_equal(expected, actual, report)
  end
end
