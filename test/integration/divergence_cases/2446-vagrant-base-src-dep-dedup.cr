describe "divergence corpus" do
  it "replays 2446-vagrant-base-src-dep-dedup" do
    expected, actual, report = divergence_transcripts(2446, "vagrant-base-src-dep-dedup")
    assert_equal(expected, actual, report)
  end
end
