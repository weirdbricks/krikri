describe "divergence corpus" do
  it "replays 2161-include-become-user-illegal-key-order" do
    expected, actual, report = divergence_transcripts(2161, "include-become-user-illegal-key-order")
    assert_equal(expected, actual, report)
  end
end
