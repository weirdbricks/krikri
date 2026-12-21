require "./deprecation_hint"
require "./task_executor/result_display"

module Krikri
  # The ONE emitter of ansible's `[WARNING]: Skipping plugin (<path>),
  # cannot load: <error>` line. Ansible's PluginLoader prints it through
  # Display.warning for every plugin type whose file import fails; krikri
  # discovers the same unloadable files from separate controller-side
  # Python wrappers (filter_plugins, test_plugins, callback_plugins and
  # vars plugins), so every loader routes through this function instead of
  # formatting its own copy. Production goes through ResultDisplay's
  # warning funnel so the line shares its capture, dedupe and ordering
  # with every other warning; specs may point warning_sink at an IO to
  # capture the raw line without touching the process's STDERR.
  module PluginLoadWarning
    extend self

    class_property warning_sink : IO? = nil

    def emit_skip_warning(path : String, error : String) : Nil
      text = "Skipping plugin (#{File.expand_path(path)}), cannot load: #{error}"
      if sink = warning_sink
        sink.puts "[WARNING]: #{text}"
      else
        ResultDisplay.emit_display_warning(text)
      end
    end
  end
end
