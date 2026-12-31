defmodule KinetixMatching.Clients.NotificationGrpc do
  @moduledoc """
  Dials the notification service over the mesh to alert a courier when a delivery is assigned.
  """

  @behaviour KinetixMatching.Clients.Notification

  require Logger

  alias KinetixMatching.Dispatch.Delivery
  alias KinetixMatching.Observability.Metrics
  alias KinetixMatching.Proto.Common.V1.IdempotencyKey
  alias KinetixMatching.Proto.Notification.V1.NotificationService.Stub
  alias KinetixMatching.Proto.Notification.V1.NotifyRequest
  alias KinetixMatching.Security.ServiceIdentity

  @connect_timeout 3_000
  @call_timeout 5_000

  @peer "notification"
  @method "/notification.v1.NotificationService/Notify"

  @impl KinetixMatching.Clients.Notification
  @spec notify_courier_assigned(String.t(), Delivery.t()) ::
          :ok | {:error, KinetixMatching.Clients.Notification.error()}
  def notify_courier_assigned(courier_principal_id, %Delivery{} = order) do
    with {:ok, host} <- host(),
         {:ok, params} <- template_params(order) do
      dial(host, courier_principal_id, order, params)
    else
      :skip -> :ok
    end
  end

  @spec dial(String.t(), String.t(), Delivery.t(), %{String.t() => String.t()}) ::
          :ok | {:error, KinetixMatching.Clients.Notification.error()}
  defp dial(host, courier_principal_id, order, params) do
    case GRPC.Stub.connect(host, connect_options()) do
      {:ok, channel} ->
        try do
          call(channel, courier_principal_id, order, params)
        after
          GRPC.Stub.disconnect(channel)
        end

      {:error, reason} ->
        Logger.warning(
          "[Notification] could not reach #{host} for delivery #{order.id}: #{inspect(reason)}"
        )

        count("unavailable")
        {:error, :unavailable}
    end
  end

  @spec call(GRPC.Channel.t(), String.t(), Delivery.t(), %{String.t() => String.t()}) ::
          :ok | {:error, KinetixMatching.Clients.Notification.error()}
  defp call(channel, courier_principal_id, order, params) do
    request = %NotifyRequest{
      recipient_principal_id: courier_principal_id,
      template: :TEMPLATE_COURIER_ASSIGNED,
      params: params,
      channels: [:CHANNEL_PUSH],
      idempotency_key: %IdempotencyKey{
        key: "courier-assigned:#{order.id}:#{order.event_sequence || 0}"
      }
    }

    case Stub.notify(channel, request, timeout: @call_timeout) do
      {:ok, %{accepted: true, already_accepted: already}} ->
        Logger.info(
          "[Notification] courier #{courier_principal_id} alerted for #{params["order_number"]}" <>
            if(already, do: " (already accepted)", else: "")
        )

        count("ok")
        :ok

      {:ok, %{accepted: false, error: %{error_code: "NO_CHANNEL_AVAILABLE"}}} ->
        Logger.debug(
          "[Notification] courier #{courier_principal_id} has no push device registered for #{params["order_number"]}"
        )

        count("ok")
        :ok

      {:ok, %{accepted: false, error: error}} ->
        Logger.warning(
          "[Notification] refused assignment alert for #{params["order_number"]}: #{inspect(error)}"
        )

        count("invalid_argument")
        {:error, :refused}

      {:error, %GRPC.RPCError{} = rpc_error} ->
        outcome = outcome_of(rpc_error.status)

        Logger.warning(
          "[Notification] failed to alert courier #{courier_principal_id} (#{outcome}): " <>
            "#{rpc_error.status} #{rpc_error.message}"
        )

        count(to_string(rpc_error.status))
        {:error, outcome}

      {:error, reason} ->
        Logger.warning("[Notification] alerting courier failed: #{inspect(reason)}")
        count("unknown")
        {:error, :unavailable}
    end
  end

  @spec template_params(Delivery.t()) :: {:ok, %{String.t() => String.t()}} | :skip
  defp template_params(%Delivery{
         id: id,
         order_number: order_number,
         awb_number: awb_number
       })
       when is_binary(order_number) and is_binary(awb_number) do
    trimmed_order = String.trim(order_number)
    trimmed_awb = String.trim(awb_number)

    if trimmed_order != "" and trimmed_awb != "" do
      {:ok,
       %{
         "order_id" => to_string(id),
         "order_number" => trimmed_order,
         "awb_number" => trimmed_awb
       }}
    else
      :skip
    end
  end

  defp template_params(%Delivery{}), do: :skip

  @refusals [
    GRPC.Status.invalid_argument(),
    GRPC.Status.not_found(),
    GRPC.Status.already_exists(),
    GRPC.Status.failed_precondition(),
    GRPC.Status.permission_denied(),
    GRPC.Status.out_of_range()
  ]

  @spec outcome_of(non_neg_integer()) :: :refused | :unavailable
  def outcome_of(status) when status in @refusals, do: :refused
  def outcome_of(_status), do: :unavailable

  @spec host() :: {:ok, String.t()} | :skip
  defp host do
    case Application.get_env(:kinetix_matching, __MODULE__, []) |> Keyword.get(:host) do
      value when is_binary(value) and value != "" -> {:ok, value}
      _unset -> :skip
    end
  end

  @spec count(String.t()) :: :ok
  defp count(grpc_code) do
    :telemetry.execute(
      Metrics.grpc_client_call_event(),
      %{count: 1},
      %{peer: @peer, grpc_method: @method, grpc_code: grpc_code}
    )
  end

  @spec connect_options() :: keyword()
  defp connect_options do
    [
      cred: credentials(),
      adapter: GRPC.Client.Adapters.Mint,
      connect_timeout: @connect_timeout
    ]
  end

  @spec credentials() :: GRPC.Credential.t()
  defp credentials do
    GRPC.Credential.new(ssl: ServiceIdentity.client_options(ServiceIdentity.load!()))
  end
end
