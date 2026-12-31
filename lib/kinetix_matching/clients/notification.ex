defmodule KinetixMatching.Clients.Notification do
  @moduledoc """
  Asks the notification service to send a push alert to a courier on dispatch events.
  """

  alias KinetixMatching.Dispatch.Delivery

  @type error :: :unavailable | :refused

  @callback notify_courier_assigned(
              courier_principal_id :: String.t(),
              order :: Delivery.t()
            ) :: :ok | {:error, error()}

  @spec impl() :: module()
  def impl do
    Application.get_env(:kinetix_matching, __MODULE__, [])
    |> Keyword.get(:impl, KinetixMatching.Clients.NotificationGrpc)
  end

  @spec notify_courier_assigned(String.t(), Delivery.t()) :: :ok | {:error, error()}
  def notify_courier_assigned(courier_principal_id, order) do
    impl().notify_courier_assigned(courier_principal_id, order)
  end
end
