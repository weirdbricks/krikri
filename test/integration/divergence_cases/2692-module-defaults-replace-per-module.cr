describe "divergence corpus" do
  it "replays 2692-module-defaults-replace-per-module" do
    expected, actual, report = divergence_transcripts(2692, "module-defaults-replace-per-module")
    assert_equal(expected, actual, report)
  end
end
