describe "divergence corpus" do
  it "replays 3877-os-error-text-repr" do
    expected, actual, report = divergence_transcripts(3877, "os-error-text-repr")
    assert_equal(expected, actual, report)
  end
end
