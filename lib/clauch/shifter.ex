defmodule Clauch.Shifter do
  use GenServer
  require Logger

  @reconnect_delay_ms 1000

  # Wire protocol — packet tags and device status codes.
  # Must stay in sync with the enums in c_src/hid_reader.c.
  @tag_report 0
  @tag_status 1
  @status_waiting 0
  @status_connected 1
  @status_disconnected 2

  defstruct [
    :cfg,
    :port,
    :total_gears,
    applied: 0,
    candidate: 0,
    timer: nil,
    busy: false,
    priming: true,
    device_status: :starting
  ]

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

    Logger.info("watching shifter → #{dest}")
    Logger.info("shift into a gear to switch model/effort (Ctrl-C to quit)")
    Logger.info("HID device: opening (waiting for first report)…")

    state = %__MODULE__{
      cfg: cfg,
      port: port,
      total_gears: total_gears,
      applied: 0,
      candidate: 0,
      timer: nil,
      busy: false,
      priming: true,
      device_status: :starting
    }

    {:ok, state}
  end

  @impl true
  def handle_info({port, {:data, <<@tag_report, report::binary>>}}, %{port: port} = state) do
    gear = Clauch.Gears.decode_gear(report)
    Logger.debug("HID report #{inspect(report, limit: 8)} → gear #{inspect(gear)}")
    state = handle_gear(gear, state)
    {:noreply, state}
  end

  def handle_info({port, {:data, <<@tag_status, status>>}}, %{port: port} = state) do
    {:noreply, handle_device_status(status, state)}
  end

  # Any other framed data means the hid_reader binary is out of sync with this
  # protocol (e.g. an old build without the leading tag byte). Surface it loudly
  # instead of dropping it silently.
  def handle_info({port, {:data, data}}, %{port: port} = state) do
    Logger.warning(
      "ignoring unrecognized packet from hid_reader (#{byte_size(data)} bytes) — " <>
        "the hid_reader binary may be stale; rebuild it with `mix compile`"
    )

    {:noreply, state}
  end

  def handle_info({port, :closed}, %{port: port} = state) do
    Logger.warning("hid_reader process exited unexpectedly, reconnecting…")
    {:noreply, schedule_reopen(state)}
  end

  def handle_info({port, {:exit_status, status}}, %{port: port} = state) do
    Logger.warning("hid_reader process exited (status #{status}), reconnecting…")
    {:noreply, schedule_reopen(state)}
  end

  def handle_info(:reopen_port, state) do
    {:noreply, %{state | port: open_hid_port(state.cfg)}}
  rescue
    e ->
      Logger.error("failed to reopen hid_reader (#{Exception.message(e)}); retrying in #{@reconnect_delay_ms}ms")
      {:noreply, schedule_reopen(state)}
  catch
    kind, reason ->
      Logger.error("failed to reopen hid_reader (#{inspect({kind, reason})}); retrying in #{@reconnect_delay_ms}ms")
      {:noreply, schedule_reopen(state)}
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

  defp handle_device_status(@status_waiting, state) do
    set_device_status(state, :waiting, "waiting for shifter to be connected…")
  end

  defp handle_device_status(@status_connected, state) do
    state
    |> set_device_status(:connected, "shifter connected")
    |> reset_gear_state()
  end

  defp handle_device_status(@status_disconnected, state) do
    state
    |> set_device_status(:disconnected, "shifter disconnected — waiting for reconnect…")
    |> reset_gear_state()
  end

  defp handle_device_status(other, state) do
    Logger.warning("HID device: unknown status code #{inspect(other)}")
    state
  end

  # Records the current device status and logs the transition.
  defp set_device_status(state, status, message) do
    Logger.info("HID device: #{message}")
    %{state | device_status: status}
  end

  # Clears in-flight gear tracking and re-arms priming, so the first report after
  # a (re)connect is adopted as the baseline position rather than delivered.
  defp reset_gear_state(state) do
    if state.timer, do: Process.cancel_timer(state.timer)
    %{state | candidate: 0, timer: nil, priming: true}
  end

  defp schedule_reopen(state) do
    Process.send_after(self(), :reopen_port, @reconnect_delay_ms)
    reset_gear_state(%{state | port: nil})
  end

  defp handle_gear(-1, state) do
    # Transient/between-gear — ignore
    state
  end

  defp handle_gear(gear, %{priming: true} = state) do
    # First real reading after startup or a (re)connect: adopt whatever gear the
    # shifter is resting in as the baseline WITHOUT delivering. This is what stops
    # a gear from being auto-selected on startup — you have to actually shift.
    name = Clauch.Gears.gear_name(gear, state.total_gears)
    Logger.info("HID device: shifter resting in gear #{name} — not sending a command; shift to change")
    %{state | applied: gear, candidate: gear, priming: false}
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
      name = Clauch.Gears.gear_name(gear, state.total_gears)
      Logger.debug("gear #{name} detected — settling for #{state.cfg.debounce_ms}ms")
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

      Logger.info("→ gear #{name}  #{label}  [#{Enum.join(cmds, "  ")}]")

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
