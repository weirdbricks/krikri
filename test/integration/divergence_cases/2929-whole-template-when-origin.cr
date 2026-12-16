describe "divergence corpus" do
  it "replays 2929-whole-template-when-origin" do
    expected, actual, report = divergence_transcripts(2929, "whole-template-when-origin")
    assert_equal(expected, actual, report)
  end
end
