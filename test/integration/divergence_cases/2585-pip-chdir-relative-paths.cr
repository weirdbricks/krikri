describe "divergence corpus" do
  it "replays 2585-pip-chdir-relative-paths" do
    expected, actual, report = divergence_transcripts(2585, "pip-chdir-relative-paths")
    assert_equal(expected, actual, report)
  end
end
