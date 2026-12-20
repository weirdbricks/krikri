require "../minitest_helper"
require "c/unistd"
require "../../src/krikri/plugin_stdio"

private def detach_stdout_for_plugin_stdio_spec : Nil
  Crystal::EventLoop.remove(STDOUT)
  STDOUT.__evloop_data = Crystal::EventLoop::Polling::Arena::INVALID_INDEX
end

private def restore_stdio_after_plugin_stdio_spec(stream : IO::FileDescriptor, saved_fd : Int32) : Nil
  return if saved_fd < 0
  begin
    stream.flush
  rescue IO::Error
  end
  saved = IO::FileDescriptor.new(saved_fd)
  stream.reopen(saved)
  saved.close
end

describe "PluginStdio.with_stdout_on_stderr" do
  exclusive!

  it "survives STDOUT being registered with the event loop from an earlier full-pipe write" do
    saved_out = LibC.dup(STDOUT.fd)
    saved_err = LibC.dup(STDERR.fd)
    reader, writer = IO.pipe(read_blocking: false, write_blocking: false)
    begin
      STDOUT.flush
      detach_stdout_for_plugin_stdio_spec
      STDOUT.reopen(writer)

      chunk = Bytes.new(4096, 0x61_u8)
      loop do
        break if LibC.write(writer.fd, chunk.to_unsafe, chunk.size) < 0
      end

      drained = Channel(Nil).new(1)
      spawn do
        buffer = Bytes.new(8192)
        reader.read(buffer)
        drained.send(nil)
      end
      STDOUT.write("x".to_slice)
      STDOUT.flush
      drained.receive

      Krikri::PluginStdio.with_stdout_on_stderr do
      end
    ensure
      detach_stdout_for_plugin_stdio_spec
      restore_stdio_after_plugin_stdio_spec(STDOUT, saved_out)
      restore_stdio_after_plugin_stdio_spec(STDERR, saved_err)
      reader.close rescue nil
      writer.close rescue nil
    end
  end
end
