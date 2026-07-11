defmodule Clauch.Gears do
  @gear_byte 1

  def neutral, do: 0

  # decode_gear/1 — takes a binary HID report, returns gear 1..8, 0 for neutral, -1 for transient
  def decode_gear(report) when is_binary(report) do
    mask = :binary.at(report, @gear_byte)
    decode_mask(mask)
  end

  defp decode_mask(0), do: 0
  defp decode_mask(mask) do
    g = :math.log2(mask) + 1
    if g == trunc(g), do: trunc(g), else: -1
  end

  # gear_name/2 — "N" for neutral, "R" for last gear (reverse), else the number as string
  def gear_name(0, _total), do: "N"
  def gear_name(gear, total) when gear == total, do: "R"
  def gear_name(gear, _total), do: to_string(gear)

  # commands_for/1 — given a gear spec map, return list of slash command strings
  def commands_for(%{"commands" => cmds}) when is_list(cmds), do: cmds
  def commands_for(spec) do
    []
    |> then(fn cmds -> if spec["model"], do: cmds ++ ["/model #{spec["model"]}"], else: cmds end)
    |> then(fn cmds -> if spec["effort"], do: cmds ++ ["/effort #{map_effort(spec["effort"])}"], else: cmds end)
  end

  defp map_effort("xhigh"), do: "max"
  defp map_effort(other), do: other
end
