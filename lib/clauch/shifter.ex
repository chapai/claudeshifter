defmodule Clauch.Shifter do
  use GenServer
  require Logger

  @restart_delay_ms 1000

  defstruct [
    :cfg,
    :reader,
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
    # Trap exits so terminate/2 runs on shutdown and stops the reader thread.
    Process.flag(:trap_exit, true)

    total_gears = map_size(cfg.gears)
    reader = start_reader(cfg)

    dest = "tmux #{cfg.tmux_target}"

    Logger.info("watching shifter → #{dest}")
    Logger.info("shift into a gear to switch model/effort (Ctrl-C to quit)")
    Logger.info("HID device: opening (waiting for first report)…")

    state = %__MODULE__{
      cfg: cfg,
      reader: reader,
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
  def terminate(_reason, state) do
    stop_reader(state.reader)
  end

  @impl true
  def handle_info({:clauch_hid, id, {:report, report}}, %{reader: {id, _}} = state) do
    gear = Clauch.Gears.decode_gear(report)
    Logger.debug("HID report #{inspect(report, limit: 8)} → gear #{inspect(gear)}")
    state = handle_gear(gear, state)
    {:noreply, state}
  end

  def handle_info({:clauch_hid, id, {:status, status}}, %{reader: {id, _}} = state) do
    {:noreply, handle_device_status(status, state)}
  end

  def handle_info({:clauch_hid, id, :stopped}, %{reader: {id, _}} = state) do
    Logger.warning("HID reader thread exited unexpectedly, restarting…")
    {:noreply, schedule_restart(state)}
  end

  # Message from a reader we've already stopped/replaced — ignore.
  def handle_info({:clauch_hid, _stale_id, _msg}, state) do
    {:noreply, state}
  end

  def handle_info(:restart_reader, state) do
    {:noreply, %{state | reader: start_reader(state.cfg)}}
  rescue
    e ->
      Logger.error("failed to restart HID reader (#{Exception.message(e)}); retrying in #{@restart_delay_ms}ms")
      {:noreply, schedule_restart(state)}
  catch
    kind, reason ->
      Logger.error("failed to restart HID reader (#{inspect({kind, reason})}); retrying in #{@restart_delay_ms}ms")
      {:noreply, schedule_restart(state)}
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

  defp handle_device_status(:waiting, state) do
    set_device_status(state, :waiting, "waiting for shifter to be connected…")
  end

  defp handle_device_status(:connected, state) do
    state
    |> set_device_status(:connected, "shifter connected")
    |> reset_gear_state()
  end

  defp handle_device_status(:disconnected, state) do
    state
    |> set_device_status(:disconnected, "shifter disconnected — waiting for reconnect…")
    |> reset_gear_state()
  end

  defp handle_device_status(other, state) do
    Logger.warning("HID device: unknown status #{inspect(other)}")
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

  defp schedule_restart(state) do
    stop_reader(state.reader)
    Process.send_after(self(), :restart_reader, @restart_delay_ms)
    reset_gear_state(%{state | reader: nil})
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

  # Starts a reader thread in the NIF; the id ties incoming messages to this
  # particular reader so a stopped one can't feed us stale reports.
  defp start_reader(cfg) do
    id = System.unique_integer([:positive, :monotonic])
    reader = Clauch.HidReader.start(cfg.device.vendor_id, cfg.device.product_id, id)
    {id, reader}
  end

  defp stop_reader(nil), do: :ok
  defp stop_reader({_id, reader}), do: Clauch.HidReader.stop(reader)
end
