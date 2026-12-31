defmodule KinetixMatching.Dispatch.AssignmentNotifierTest do
  use KinetixMatching.DataCase, async: false

  import KinetixMatching.TrackingFixtures

  alias KinetixMatching.Dispatch
  alias KinetixMatching.FakeNotification
  alias KinetixMatching.Tracking
  alias KinetixMatching.Tracking.StateCache

  @pickup {-6.2000, 106.8166}

  setup do
    FakeNotification.reset()
    Enum.each(StateCache.all(), &StateCache.delete(&1.courier_principal_id))
    :ok
  end

  test "assigning an order triggers a courier push notification with the assigned order" do
    driver = driver_fixture(%{capacity_kg: 10})

    on_exit(fn ->
      _ = Tracking.stop_tracking(driver.id)
      _ = StateCache.delete(driver.id)
    end)

    {:ok, _pid} = Tracking.start_tracking(driver.id)
    {:ok, _driver} = Tracking.set_status(driver.id, :online)

    :ok =
      Tracking.track_location(
        driver.id,
        telemetry_attrs(%{latitude: elem(@pickup, 0), longitude: elem(@pickup, 1)})
      )

    {:ok, _state} = Tracking.fetch_state(driver.id)

    {:ok, assigned} =
      Dispatch.dispatch_for_order(
        "ORD-ASSIGN-PUSH-#{System.unique_integer([:positive])}",
        "merchant-push-1",
        @pickup,
        {-6.2100, 106.8200},
        2_000
      )

    courier = driver.id
    assert [{^courier, notified}] = FakeNotification.calls()
    assert notified.id == assigned.id
    assert notified.order_number == assigned.order_number
    assert notified.awb_number == assigned.awb_number
    assert notified.status == :assigned
  end
end
