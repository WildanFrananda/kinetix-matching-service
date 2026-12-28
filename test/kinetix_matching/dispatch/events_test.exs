defmodule KinetixMatching.Dispatch.EventsTest do
  use ExUnit.Case, async: false

  alias KinetixMatching.Dispatch.Delivery
  alias KinetixMatching.Dispatch.Events
  alias KinetixMatching.FakePositionPublisher

  setup do
    FakePositionPublisher.reset()
    :ok = Events.subscribe_orders()
    :ok
  end

  test "broadcast_order publishes order.status.updated envelopes with mapped milestones" do
    now = DateTime.utc_now()

    cases = [
      {:pending, "PENDING_COURIER", 1},
      {:assigned, "COURIER_ASSIGNED", 2},
      {:picked_up, "PICKED_UP", 3},
      {:delivered, "DELIVERED", 4},
      {:cancelled, "CANCELLED", 5}
    ]

    for {status, expected_milestone, seq} <- cases do
      FakePositionPublisher.reset()

      order = %Delivery{
        id: 100 + seq,
        order_number: "ORD-20261228-TEST000#{seq}",
        awb_number: "KNX-AWB-#{seq}",
        status: status,
        courier_principal_id: "courier-1",
        assigned_at: now,
        delivered_at: if(status == :delivered, do: now, else: nil),
        event_sequence: seq
      }

      assert :ok = Events.broadcast_order(order)
      assert_receive {:order_changed, ^order}

      assert [{order_number, env}] = FakePositionPublisher.published()
      assert order_number == order.order_number
      assert env.event == "order.status.updated"
      assert env.schemaVersion == 1
      assert env.orderId == order.order_number
      assert env.sequence == seq
      assert is_binary(env.eventId)
      assert is_binary(env.occurredAt)
      assert env.data.orderNumber == order.order_number
      assert env.data.awbNumber == order.awb_number
      assert env.data.status == Atom.to_string(status)
      assert env.data.milestone == expected_milestone
      assert env.data.courierPrincipalId == "courier-1"
      assert env.data.eventSequence == seq
    end
  end

  test "broadcast_order skips Redis publish when order_number is nil or blank" do
    order = %Delivery{id: 1, order_number: nil, status: :assigned, event_sequence: 2}

    assert :ok = Events.broadcast_order(order)
    assert_receive {:order_changed, ^order}
    assert [] = FakePositionPublisher.published()
  end
end
