describe "divergence corpus" do
  it "replays 2536-seboolean-validation-order" do
    expected, actual, report = divergence_transcripts(2536, "seboolean-validation-order")
    assert_equal(expected, actual, report)
  end
end
