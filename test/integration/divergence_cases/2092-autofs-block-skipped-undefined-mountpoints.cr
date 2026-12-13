describe "divergence corpus" do
  it "replays 2092-autofs-block-skipped-undefined-mountpoints" do
    expected, actual, report = divergence_transcripts(2092, "autofs-block-skipped-undefined-mountpoints")
    assert_equal(expected, actual, report)
  end
end
