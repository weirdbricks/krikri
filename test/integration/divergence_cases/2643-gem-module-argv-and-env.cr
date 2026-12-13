describe "divergence corpus" do
  it "replays 2643-gem-module-argv-and-env" do
    expected, actual, report = divergence_transcripts(2643, "gem-module-argv-and-env")
    assert_equal(expected, actual, report)
  end
end
