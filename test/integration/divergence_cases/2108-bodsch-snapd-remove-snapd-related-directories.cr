describe "divergence corpus" do
  it "replays 2108-bodsch-snapd-remove-snapd-related-directories" do
    expected, actual, report = divergence_transcripts(2108, "bodsch-snapd-remove-snapd-related-directories")
    assert_equal(expected, actual, report)
  end
end
