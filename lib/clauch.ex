defmodule Clauch do
  def main(_args) do
    Application.ensure_all_started(:clauch)
    Process.sleep(:infinity)
  end
end
