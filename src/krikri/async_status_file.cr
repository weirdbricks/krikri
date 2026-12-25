module Krikri
  # The two file operations `__async_run` makes for its job: writing the status
  # file (the module's result, or the async timeout record) and removing the
  # job's config. The entry point's timeout fiber and its final write share
  # these, so the permission and rename discipline cannot drift between them.
  module AsyncStatusFile
    # Writes *json* to *status_path* by way of *tmp_path*, which the caller
    # names. The timeout writer and the final writer each pass their own tmp
    # name, so a write from one can race the other without the bytes of the
    # two interleaving in one file.
    #
    # The tmp file is created 0600 (the mode is applied at creation, so it
    # never exists wider) and chmodded again before the first byte, which also
    # covers a stale tmp left by an earlier run that kept a wider mode. Status
    # payloads can carry module output, and the job dir path is predictable.
    # The rename is atomic: a reader sees the old file or the complete new one.
    def self.write(status_path : String, tmp_path : String, json : String) : Nil
      File.open(tmp_path, "w", perm: 0o600) do |io|
        io.chmod(0o600)
        io.write(json.to_slice)
      end
      File.rename(tmp_path, status_path)
    end

    # Removes the job's config once its result is in place. The config holds
    # the module's params and wire vars, passwords included, so a config that
    # stays behind is worth reporting. A config that is already gone is the
    # normal case and is not reported.
    #
    # Any other failure is written to *io* and not raised. The status file has
    # already been renamed into place, so the job's result is safe; raising
    # would only turn a finished job into an uncaught crash, and the controller
    # spawns this process with its stderr closed, so nobody would read the
    # trace either. The controller's async_status cleanup sweeps a leftover
    # config, because it is marked as krikri's own sidecar.
    def self.remove_config(config_path : String, io : IO = STDERR) : Nil
      File.delete(config_path)
    rescue File::NotFoundError
      nil
    rescue error : IO::Error
      io.puts "krikri-playbook: could not remove job config #{config_path}: #{error.message}"
    end
  end
end
