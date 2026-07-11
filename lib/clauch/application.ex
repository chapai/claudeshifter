defmodule Clauch.Application do
  use Application

  @impl true
  def start(_type, _args) do
    cfg = Clauch.Config.load()
    check_transport!(cfg)

    children = [
      {Clauch.Shifter, cfg}
    ]

    opts = [strategy: :one_for_one, name: Clauch.Supervisor]
    Supervisor.start_link(children, opts)
  end

  defp check_transport!(%{tmux_target: target}) do
    unless Clauch.Transport.Tmux.available?() do
      raise """
      clauch: tmux is not installed or not in PATH.
      Install tmux or switch to transport=applescript in config.json.
      """
    end

    unless Clauch.Transport.Tmux.has_target?(target) do
      raise """
      clauch: tmux session/target "#{target}" not found.
      Start it first:  tmux new -s #{target} 'claude'
      Or update tmuxTarget in config.json.
      """
    end

    :ok
  end
end
