defmodule Clauch.Transport.Tmux do
  require Logger

  @clear_keys %{
    "kill-line" => ["C-a", "C-k"],
    "ctrl-u"    => ["C-u"],
    "none"      => []
  }

  def available?() do
    case System.cmd("tmux", ["-V"], stderr_to_stdout: true) do
      {_, 0} -> true
      _      -> false
    end
  rescue
    _ -> false
  end

  def has_target?(target) do
    case System.cmd("tmux", ["has-session", "-t", target], stderr_to_stdout: true) do
      {_, 0} -> true
      _      -> false
    end
  rescue
    _ -> false
  end

  def deliver(commands, cfg) do
    target = cfg.tmux_target
    clear_method = cfg.clear_method
    debounce_ms = cfg.debounce_ms

    # Send clear keys
    clear_keys = Map.get(@clear_keys, clear_method, [])
    Enum.each(clear_keys, fn key ->
      send_key(target, key)
    end)

    # Send each command followed by Enter
    commands
    |> Enum.with_index()
    |> Enum.each(fn {cmd, idx} ->
      if idx > 0 do
        Process.sleep(debounce_ms)
      end
      send_literal(target, cmd)
      send_key(target, "Enter")
    end)

    :ok
  end

  defp send_key(target, key) do
    case System.cmd("tmux", ["send-keys", "-t", target, key, ""], stderr_to_stdout: true) do
      {_, 0} -> :ok
      {out, code} ->
        Logger.warning("tmux send-keys #{key} failed (#{code}): #{out}")
        :error
    end
  end

  defp send_literal(target, text) do
    case System.cmd("tmux", ["send-keys", "-t", target, "-l", text], stderr_to_stdout: true) do
      {_, 0} -> :ok
      {out, code} ->
        Logger.warning("tmux send-keys -l failed (#{code}): #{out}")
        :error
    end
  end
end
