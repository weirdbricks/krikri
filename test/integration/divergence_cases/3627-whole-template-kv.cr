describe "divergence corpus" do
  it "replays 3627-whole-template-kv" do
    expected, actual, report = divergence_transcripts(3627, "whole-template-kv")
    assert_equal(expected, actual, report)
  end
end
