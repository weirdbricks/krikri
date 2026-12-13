describe "divergence corpus" do
  it "replays 2750-subelements-missing-subkey" do
    expected, actual, report = divergence_transcripts(2750, "subelements-missing-subkey")
    assert_equal(expected, actual, report)
  end
end
