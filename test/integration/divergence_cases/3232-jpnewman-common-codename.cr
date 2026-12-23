describe "divergence corpus" do
  it "replays 3232-jpnewman-common-codename" do
    expected, actual, report = divergence_transcripts(3232, "jpnewman-common-codename")
    assert_equal(expected, actual, report)
  end
end
