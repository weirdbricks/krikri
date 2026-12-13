describe "divergence corpus" do
  it "replays 2392-ctorgalson-vim-check-version-empty-stdout" do
    expected, actual, report = divergence_transcripts(2392, "ctorgalson-vim-check-version-empty-stdout")
    assert_equal(expected, actual, report)
  end
end
