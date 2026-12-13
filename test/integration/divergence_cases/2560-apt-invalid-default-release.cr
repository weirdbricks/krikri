describe "divergence corpus" do
  it "replays 2560-apt-invalid-default-release" do
    expected, actual, report = divergence_transcripts(2560, "apt-invalid-default-release")
    assert_equal(expected, actual, report)
  end
end
