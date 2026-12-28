defmodule KinetixMatching.Dispatch.Events do
  @moduledoc """
  Topic names and typed events for dispatch broadcasts.
  """

  alias KinetixMatching.Dispatch.Delivery, as: Order
  alias KinetixMatching.Observability.UUIDv7
  alias KinetixMatching.Tracking.PositionPublisher
  alias KinetixMatching.Types

  @pubsub KinetixMatching.PubSub

  @orders_topic "dispatch:orders"
  @schema_version 1

  @typedoc "Every message a dispatch subscriber can receive."
  @type event ::
          {:order_assigned, Order.t()}
          | {:order_updated, Order.t()}
          | {:order_unassigned, Order.t()}

  @typedoc "Result of a subscription; mirrors `Phoenix.PubSub.subscribe/2`."
  @type subscribe_result :: :ok | {:error, {:already_registered, pid()}}

  @spec driver_topic(Types.principal_id()) :: String.t()
  def driver_topic(courier_principal_id), do: "dispatch:driver:#{courier_principal_id}"

  @spec subscribe_driver(Types.principal_id()) :: subscribe_result()
  def subscribe_driver(courier_principal_id) do
    Phoenix.PubSub.subscribe(@pubsub, driver_topic(courier_principal_id))
  end

  @spec broadcast(Types.principal_id(), event()) :: :ok
  def broadcast(courier_principal_id, event) do
    :ok = Phoenix.PubSub.broadcast(@pubsub, driver_topic(courier_principal_id), event)
  end

  @spec subscribe_orders() :: subscribe_result()
  def subscribe_orders do
    Phoenix.PubSub.subscribe(@pubsub, @orders_topic)
  end

  @spec broadcast_order(Order.t()) :: :ok
  def broadcast_order(%Order{} = order) do
    :ok = Phoenix.PubSub.broadcast(@pubsub, @orders_topic, {:order_changed, order})
    :ok = publish_order_status(order)
  end

  @spec publish_order_status(Order.t()) :: :ok
  defp publish_order_status(%Order{order_number: order_number} = order)
       when is_binary(order_number) and order_number != "" do
    envelope = %{
      event: "order.status.updated",
      eventId: UUIDv7.generate(),
      schemaVersion: @schema_version,
      orderId: order_number,
      sequence: order.event_sequence,
      occurredAt: DateTime.to_iso8601(DateTime.utc_now()),
      data: %{
        orderNumber: order_number,
        awbNumber: order.awb_number,
        status: Atom.to_string(order.status),
        milestone: milestone_of(order.status),
        courierPrincipalId: order.courier_principal_id,
        assignedAt: iso8601(order.assigned_at),
        deliveredAt: iso8601(order.delivered_at),
        eventSequence: order.event_sequence
      }
    }

    _ = PositionPublisher.publish_position(order_number, envelope)
    :ok
  end

  defp publish_order_status(_order), do: :ok

  @spec milestone_of(atom()) :: String.t()
  defp milestone_of(:pending), do: "PENDING_COURIER"
  defp milestone_of(:assigned), do: "COURIER_ASSIGNED"
  defp milestone_of(:picked_up), do: "PICKED_UP"
  defp milestone_of(:delivered), do: "DELIVERED"
  defp milestone_of(:cancelled), do: "CANCELLED"
  defp milestone_of(other), do: other |> Atom.to_string() |> String.upcase()

  @spec iso8601(DateTime.t() | nil) :: String.t() | nil
  defp iso8601(nil), do: nil
  defp iso8601(%DateTime{} = timestamp), do: DateTime.to_iso8601(timestamp)
end
