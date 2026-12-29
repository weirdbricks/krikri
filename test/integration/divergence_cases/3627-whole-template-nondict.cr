describe "divergence corpus" do
  it "replays 3627-whole-template-nondict" do
    expected, actual, report = divergence_transcripts(3627, "whole-template-nondict")
    assert_equal(expected, actual, report)
  end
end
