defmodule Clauch.Transport do
  def deliver(commands, cfg) do
    Clauch.Transport.Tmux.deliver(commands, cfg)
  end
end
