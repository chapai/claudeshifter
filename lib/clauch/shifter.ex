defmodule Clauch.Shifter do
  use GenServer
  require Logger

  defstruct [:cfg, :port, :total_gears, applied: 0, candidate: 0, timer: nil, busy: false]

  # --- Public API ---

  def start_link(cfg) do
    GenServer.start_link(__MODULE__, cfg, name: __MODULE__)
  end

  # --- GenServer Callbacks ---

  @impl true
  def init(cfg) do
    total_gears = map_size(cfg.gears)
    port = open_hid_port(cfg)

    dest = "tmux #{cfg.tmux_target}"

    IO.puts("clauch: watching shifter → #{dest}")
    IO.puts("Shift into a gear to switch model/effort. Ctrl-C to quit.\n")

    state = %__MODULE__{
      cfg: cfg,
      port: port,
      total_gears: total_gears,
      applied: 0,
      candidate: 0,
      timer: nil,
      busy: false
    }

    {:ok, state}
  end

  @impl true
  def handle_info({port, {:data, data}}, %{port: port} = state) do
    gear = Clauch.Gears.decode_gear(data)
    state = handle_gear(gear, state)
    {:noreply, state}
  end

  def handle_info({port, :closed}, %{port: port} = state) do
    Logger.info("HID device closed")
    {:stop, :normal, state}
  end

  def handle_info({port, {:exit_status, status}}, %{port: port} = state) do
    Logger.info("HID device closed (exit status #{status})")
    {:stop, :normal, state}
  end

  def handle_info({:settle, gear}, state) do
    if state.candidate == gear and not state.busy do
      state = start_delivery(gear, state)
      {:noreply, state}
    else
      {:noreply, state}
    end
  end

  def handle_info({:delivery_done, gear}, state) do
    {:noreply, %{state | applied: gear, busy: false}}
  end

  def handle_info({:delivery_error, reason}, state) do
    Logger.error("delivery error: #{inspect(reason)}")
    {:noreply, %{state | busy: false}}
  end

  def handle_info(msg, state) do
    Logger.debug("unhandled message: #{inspect(msg)}")
    {:noreply, state}
  end

  # --- Private Helpers ---

  defp handle_gear(-1, state) do
    # Transient/between-gear — ignore
    state
  end

  defp handle_gear(gear, %{candidate: gear} = state) do
    # Same as current candidate — ignore
    state
  end

  defp handle_gear(gear, state) do
    # Cancel existing debounce timer
    if state.timer, do: Process.cancel_timer(state.timer)

    # Update candidate
    state = %{state | candidate: gear, timer: nil}

    # Neutral or already applied — no timer needed
    if gear == Clauch.Gears.neutral() or gear == state.applied do
      state
    else
      timer = Process.send_after(self(), {:settle, gear}, state.cfg.debounce_ms)
      %{state | timer: timer}
    end
  end

  defp start_delivery(gear, state) do
    gear_key = to_string(gear)
    spec = Map.get(state.cfg.gears, gear_key)

    if spec == nil do
      Logger.warning("No spec for gear #{gear}")
      state
    else
      cmds = Clauch.Gears.commands_for(spec)
      name = Clauch.Gears.gear_name(gear, state.total_gears)
      label = spec["label"] || ""

      IO.puts("→ Gear #{name}  #{label}  [#{Enum.join(cmds, "  ")}]")

      parent = self()
      cfg = state.cfg

      Task.start(fn ->
        try do
          Clauch.Transport.deliver(cmds, cfg)
          send(parent, {:delivery_done, gear})
        rescue
          e -> send(parent, {:delivery_error, Exception.message(e)})
        catch
          kind, reason -> send(parent, {:delivery_error, {kind, reason}})
        end
      end)

      %{state | busy: true}
    end
  end

  defp open_hid_port(cfg) do
    path = find_hid_reader()
    vid = cfg.device.vendor_id |> Integer.to_string(16) |> String.downcase()
    pid = cfg.device.product_id |> Integer.to_string(16) |> String.downcase()

    Port.open({:spawn_executable, path}, [
      :binary,
      {:packet, 2},
      {:args, [vid, pid]},
      :exit_status
    ])
  end

  defp find_hid_reader() do
    escript_dir =
      try do
        :escript.script_name() |> to_string() |> Path.dirname()
      rescue
        _ -> nil
      end

    candidates =
      (if escript_dir, do: [Path.join([escript_dir, "priv", "hid_reader"])], else: []) ++
        [Path.join([File.cwd!(), "priv", "hid_reader"])]

    case Enum.find(candidates, &File.exists?/1) do
      nil ->
        raise """
        clauch: hid_reader binary not found.
        Expected at one of:
        #{Enum.join(candidates, "\n")}
        Run `mix compile` to build it.
        """

      path ->
        path
    end
  end
end
