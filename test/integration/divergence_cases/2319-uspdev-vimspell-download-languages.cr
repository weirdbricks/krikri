describe "divergence corpus" do
  it "replays 2319-uspdev-vimspell-download-languages" do
    expected, actual, report = divergence_transcripts(2319, "uspdev-vimspell-download-languages")
    assert_equal(expected, actual, report)
  end
end
