describe "divergence corpus" do
  it "replays 2441-andrewrothstein-miniconda-check-conda-version" do
    expected, actual, report = divergence_transcripts(2441, "andrewrothstein-miniconda-check-conda-version")
    assert_equal(expected, actual, report)
  end
end
