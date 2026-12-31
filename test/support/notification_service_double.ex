defmodule KinetixMatching.NotificationServiceDouble do
  @moduledoc """
  Notification's gRPC server as the client suite needs it: it records each Notify call it receives.
  """

  use GRPC.Server, service: KinetixMatching.Proto.Notification.V1.NotificationService.Service

  alias KinetixMatching.Proto.Notification.V1.NotifyRequest
  alias KinetixMatching.Proto.Notification.V1.NotifyResponse

  @listener :notification_service_double_listener

  @spec listen() :: true
  def listen, do: Process.register(self(), @listener)

  @spec notify(NotifyRequest.t(), GRPC.Server.Stream.t()) :: NotifyResponse.t()
  def notify(%NotifyRequest{} = request, _stream) do
    send(@listener, {:notify, request})

    %NotifyResponse{
      accepted: true,
      notification_id: "notif-double-1",
      already_accepted: false
    }
  end
end
