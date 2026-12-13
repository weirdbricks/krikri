describe "divergence corpus" do
  it "replays 2032-bertvv-bind-main-bind-config-file" do
    expected, actual, report = divergence_transcripts(2032, "bertvv-bind-main-bind-config-file")
    assert_equal(expected, actual, report)
  end
end
