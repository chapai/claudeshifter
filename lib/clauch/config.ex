defmodule Clauch.Config do
  defstruct [:device, :tmux_target, :clear_method, :debounce_ms, :key_delay, :cmd_delay, :gears]

  def load() do
    path = System.get_env("CLAUCH_CONFIG") || find_config()
    raw = YamlElixir.read_from_file!(path)
    parse(raw)
  end

  defp find_config() do
    candidates =
      [Path.join(File.cwd!(), "config.yaml")] ++
        escript_candidate() ++
        [Path.join(user_config_dir(), "config.yaml")]

    case Enum.find(candidates, &File.exists?/1) do
      nil ->
        raise """
        clauch: no config file found. Looked in:
        #{Enum.map_join(candidates, "\n", &("  " <> &1))}

        Create one at #{List.last(candidates)} or set CLAUCH_CONFIG=/path/to/config.yaml.
        """

      path ->
        path
    end
  end

  # config.yaml sitting next to the escript binary, when running as one.
  defp escript_candidate() do
    dir = :escript.script_name() |> to_string() |> Path.dirname()
    [Path.join(dir, "config.yaml")]
  rescue
    _ -> []
  end

  # ~/.config/clauch (honors XDG_CONFIG_HOME).
  defp user_config_dir() do
    base = System.get_env("XDG_CONFIG_HOME") || Path.join(System.user_home!(), ".config")
    Path.join(base, "clauch")
  end

  defp parse(raw) do
    %__MODULE__{
      device: parse_device(raw["device"]),
      tmux_target: raw["tmuxTarget"] || "claude",
      clear_method: raw["clearMethod"] || "kill-line",
      debounce_ms: raw["debounceMs"] || 200,
      key_delay: raw["keyDelay"] || 0.12,
      cmd_delay: raw["cmdDelay"] || 0.35,
      gears: raw["gears"] || %{}
    }
  end

  defp parse_device(%{"vendorId" => vid, "productId" => pid}) do
    %{vendor_id: parse_hex(vid), product_id: parse_hex(pid)}
  end

  defp parse_hex("0x" <> rest), do: String.to_integer(rest, 16)
  defp parse_hex("0X" <> rest), do: String.to_integer(rest, 16)
  defp parse_hex(s) when is_binary(s), do: String.to_integer(s, 16)
  defp parse_hex(n) when is_integer(n), do: n
end
