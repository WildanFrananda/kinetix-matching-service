defmodule KinetixMatching.FakeNotification do
  @moduledoc """
  The notification service, as the suite needs it: answering on command and recording alerts.
  """

  @behaviour KinetixMatching.Clients.Notification

  alias KinetixMatching.Dispatch.Delivery

  @agent __MODULE__

  @spec start() :: :ok
  def start do
    case Agent.start_link(fn -> %{result: :ok, calls: []} end, name: @agent) do
      {:ok, _pid} -> :ok
      {:error, {:already_started, _pid}} -> reset()
    end
  end

  @spec reset() :: :ok
  def reset, do: Agent.update(@agent, fn _ -> %{result: :ok, calls: []} end)

  @spec always(:ok | {:error, atom()}) :: :ok
  def always(result), do: Agent.update(@agent, &%{&1 | result: result})

  @spec calls() :: [{String.t(), Delivery.t()}]
  def calls, do: Agent.get(@agent, & &1.calls) |> Enum.reverse()

  @impl KinetixMatching.Clients.Notification
  def notify_courier_assigned(courier_principal_id, %Delivery{} = order) do
    Agent.get_and_update(@agent, fn state ->
      {
        state.result,
        %{state | calls: [{courier_principal_id, order} | state.calls]}
      }
    end)
  end
end
