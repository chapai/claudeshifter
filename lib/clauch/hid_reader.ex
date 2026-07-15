defmodule Clauch.HidReader do
  @moduledoc """
  Rustler NIF that reads HID reports from the shifter.

  `start/3` spawns a Rust thread that owns the device: it polls until the
  device appears, reads reports, and auto-recovers on unplug/replug. The
  thread sends messages to the calling process:

      {:clauch_hid, id, {:report, binary}}
      {:clauch_hid, id, {:status, :waiting | :connected | :disconnected}}
      {:clauch_hid, id, :stopped}

  `id` is caller-chosen and echoed in every message, so messages from a
  stopped/replaced reader can be told apart from the current one. `:stopped`
  arrives when the thread exits for any reason — after `stop/1`, or on its own
  if the HID backend fails to initialize.

  The NIF library is loaded from `priv/hid_reader.so`. Escripts can't load
  NIFs from inside their archive, so `priv/` must sit on the filesystem next
  to the escript binary (mirroring how the Homebrew formula installs it); in
  dev, the app's real priv dir and `./priv` work too.
  """

  @on_load :load_nif

  def load_nif do
    case Enum.find(nif_candidates(), &File.exists?(&1 <> ".so")) do
      nil ->
        IO.puts(:stderr, """
        clauch: hid_reader NIF library not found.
        Expected at one of:
        #{Enum.map_join(nif_candidates(), "\n", &(&1 <> ".so"))}
        Run `mix compile` to build it.
        """)

        {:error, :nif_not_found}

      path ->
        :erlang.load_nif(String.to_charlist(path), 0)
    end
  end

  @doc "Starts a reader thread owned by the calling process. Returns a NIF resource handle."
  def start(_vendor_id, _product_id, _id), do: :erlang.nif_error(:nif_not_loaded)

  @doc "Signals the reader thread to exit; it confirms with a `:stopped` message."
  def stop(_reader), do: :erlang.nif_error(:nif_not_loaded)

  # Paths WITHOUT the .so extension — :erlang.load_nif appends it itself.
  defp nif_candidates do
    escript_priv =
      try do
        :escript.script_name() |> to_string() |> Path.dirname() |> Path.join("priv/hid_reader")
      rescue
        _ -> nil
      end

    app_priv =
      case :code.priv_dir(:clauch) do
        {:error, _} -> nil
        dir -> Path.join(to_string(dir), "hid_reader")
      end

    [escript_priv, Path.join(File.cwd!(), "priv/hid_reader"), app_priv]
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq()
  end
end
