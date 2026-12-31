defmodule KinetixMatching.Dispatch.AssignmentNotifier do
  @moduledoc """
  Triggers a best-effort push notification when a delivery is assigned to a courier.

  In production the gRPC call runs inside `KinetixMatching.Dispatch.NotificationSupervisor` so
  assignment latency and outcome never depend on notification availability. In `:test` it runs
  synchronously against `KinetixMatching.FakeNotification`.
  """

  require Logger

  alias KinetixMatching.Clients.Notification
  alias KinetixMatching.Dispatch.Delivery
  alias KinetixMatching.Types

  @supervisor KinetixMatching.Dispatch.NotificationSupervisor

  @spec notify_assigned(Delivery.t(), Types.principal_id()) :: :ok
  def notify_assigned(%Delivery{} = order, courier_principal_id)
      when is_binary(courier_principal_id) and courier_principal_id != "" do
    if async?() do
      spawn_notification(order, courier_principal_id)
    else
      _ = Notification.notify_courier_assigned(courier_principal_id, order)
      :ok
    end
  end

  def notify_assigned(%Delivery{}, _courier_principal_id), do: :ok

  @spec spawn_notification(Delivery.t(), Types.principal_id()) :: :ok
  defp spawn_notification(order, courier_principal_id) do
    case Task.Supervisor.start_child(@supervisor, fn ->
           Notification.notify_courier_assigned(courier_principal_id, order)
         end) do
      {:ok, _pid} ->
        :ok

      {:error, reason} ->
        Logger.warning(
          "[Notification] could not schedule assignment push for delivery #{order.id}: #{inspect(reason)}"
        )

        :ok
    end
  end

  @spec async?() :: boolean()
  defp async? do
    Application.get_env(:kinetix_matching, __MODULE__, [])
    |> Keyword.get(:async, true)
  end
end
