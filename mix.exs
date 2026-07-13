defmodule Clauch.MixProject do
  use Mix.Project

  def project do
    [
      app: :clauch,
      version: "0.1.3",
      elixir: "~> 1.14",
      start_permanent: Mix.env() == :prod,
      package: [licenses: ["WTFPL"]],
      compilers: [:elixir_make] ++ Mix.compilers(),
      deps: deps(),
      escript: [main_module: Clauch]
    ]
  end

  def application do
    [
      extra_applications: [:logger],
      mod: {Clauch.Application, []}
    ]
  end

  defp deps do
    [
      {:yaml_elixir, "~> 2.9"},
      {:elixir_make, "~> 0.8", runtime: false}
    ]
  end
end
