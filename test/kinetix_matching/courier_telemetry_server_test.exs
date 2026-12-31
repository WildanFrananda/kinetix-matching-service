defmodule KinetixMatching.CourierTelemetryServerTest do
  use KinetixMatching.DataCase, async: false

  import KinetixMatching.DeliveryProof
  import KinetixMatching.TrackingFixtures

  alias Ecto.Adapters.SQL.Sandbox
  alias KinetixMatching.CourierTelemetryServer
  alias KinetixMatching.Dispatch
  alias KinetixMatching.Dispatch.Delivery, as: Order
  alias KinetixMatching.FakeIdentity
  alias KinetixMatching.FakeOrder
  alias KinetixMatching.Proto.Common.V1.GeoPoint
  alias KinetixMatching.Proto.Common.V1.Money
  alias KinetixMatching.Proto.Fleet.V1.DispatchCourierRequest
  alias KinetixMatching.Proto.Fleet.V1.GetDispatchCallContextRequest
  alias KinetixMatching.Proto.Fleet.V1.GetDispatchShadowSnapshotRequest
  alias KinetixMatching.Proto.Fleet.V1.GetDispatchShadowSnapshotResponse
  alias KinetixMatching.Tracking
  alias KinetixMatching.Tracking.StateCache

  @pickup {-6.1754, 106.8272}
  @merchant "11111111-2222-3333-4444-555555555555"

  setup do
    Enum.each(StateCache.all(), &StateCache.delete(&1.courier_principal_id))
    :ok = FakeIdentity.start()
    :ok = FakeIdentity.reset()
    :ok = FakeOrder.start()
    :ok = FakeOrder.reset()
    :ok
  end

  defp order_number, do: "ORD-#{System.unique_integer([:positive])}"

  defp dispatch_without_point(number, which) do
    pickup =
      if which == :pickup,
        do: nil,
        else: %GeoPoint{latitude: elem(@pickup, 0), longitude: elem(@pickup, 1)}

    delivery =
      if which == :delivery, do: nil, else: %GeoPoint{latitude: -6.2088, longitude: 106.8456}

    CourierTelemetryServer.dispatch_courier(
      %DispatchCourierRequest{
        merchant_principal_id: @merchant,
        order_number: number,
        pickup_point: pickup,
        delivery_point: delivery
      },
      nil
    )
  end

  defp track!(driver) do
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
    driver
  end

  defp payable_driver do
    principal = "principal-#{System.unique_integer([:positive])}"
    {track!(active_driver_fixture(principal)), principal}
  end

  defp dispatch(number) do
    CourierTelemetryServer.dispatch_courier(
      %DispatchCourierRequest{
        merchant_principal_id: @merchant,
        order_id: "the caller's own id, not ours",
        order_number: number,
        pickup_point: %GeoPoint{latitude: elem(@pickup, 0), longitude: elem(@pickup, 1)},
        delivery_point: %GeoPoint{latitude: -6.2088, longitude: 106.8456}
      },
      nil
    )
  end

  describe "a dispatch that succeeds" do
    test "books a fleet job for an order number it has never seen" do
      payable_driver()
      number = order_number()

      assert Repo.get_by(Order, order_number: number) == nil

      assert dispatch(number).success == true

      booked = Repo.get_by(Order, order_number: number)
      assert booked.status == :assigned
      assert booked.merchant_principal_id == @merchant
    end

    test "answers with the driver's principal, which is who gets paid" do
      {driver, principal} = payable_driver()

      res = dispatch(order_number())

      assert res.assigned_driver_principal_id == principal
      assert res.vehicle == driver.vehicle_plate
      assert String.starts_with?(res.dispatch_ref, "DISP-")
    end

    test "does not name the person's PII" do
      payable_driver()

      res = dispatch(order_number())

      assert res.assigned_driver_name == ""
      assert res.assigned_driver_phone == ""
    end

    test "makes up no arrival time it does not know" do
      payable_driver()

      res = dispatch(order_number())

      assert res.success
      assert res.eta_minutes == 0
    end

    test "issues a tracking number with the dispatch" do
      payable_driver()
      number = order_number()

      res = dispatch(number)

      assert String.starts_with?(res.awb_number, "KNX-")
      assert Repo.get_by(Order, order_number: number).awb_number == res.awb_number
    end

    test "answers the same tracking number when the same order is dispatched twice" do
      payable_driver()
      number = order_number()

      first = dispatch(number)
      second = dispatch(number)

      assert first.awb_number != ""
      assert second.awb_number == first.awb_number
    end

    test "books the job at the points the caller gave, without asking anyone where they are" do
      payable_driver()
      number = order_number()

      dispatch(number)

      job = Repo.get_by!(Order, order_number: number)
      assert job.pickup_latitude == elem(@pickup, 0)
      assert job.pickup_longitude == elem(@pickup, 1)
      assert job.dropoff_latitude == -6.2088
      assert job.dropoff_longitude == 106.8456
    end

    test "a repeated dispatch finds the job it already booked" do
      payable_driver()
      number = order_number()

      first = dispatch(number)
      second = dispatch(number)

      assert first.success == true
      assert second.success == true
      assert first.dispatch_ref == second.dispatch_ref
      assert Repo.aggregate(Order, :count) == 1
    end

    test "persists human-readable pickup, dropoff, recipient, tier, and shipping fee context" do
      payable_driver()
      number = order_number()

      res =
        CourierTelemetryServer.dispatch_courier(
          %DispatchCourierRequest{
            merchant_principal_id: @merchant,
            customer_principal_id: "  cust-principal-42  ",
            order_number: number,
            pickup_point: %GeoPoint{latitude: elem(@pickup, 0), longitude: elem(@pickup, 1)},
            delivery_point: %GeoPoint{latitude: -6.2088, longitude: 106.8456},
            pickup_address_text: "  Jl. Sudirman No. 1, Jakarta  ",
            delivery_address_text: "Jl. Thamrin No. 9, Jakarta",
            merchant_store_name: "Kinetix Flagship",
            recipient_name: "Budi Santoso",
            shipping_service_tier: "INSTANT",
            shipping_fee: %Money{amount_minor: 1_500_000, currency: "idr"}
          },
          nil
        )

      assert res.success == true

      job = Repo.get_by!(Order, order_number: number)
      assert job.customer_principal_id == "cust-principal-42"
      assert job.pickup_address == "Jl. Sudirman No. 1, Jakarta"
      assert job.dropoff_address == "Jl. Thamrin No. 9, Jakarta"
      assert job.merchant_store_name == "Kinetix Flagship"
      assert job.recipient_name == "Budi Santoso"
      assert job.shipping_service_tier == "INSTANT"
      assert job.shipping_fee_minor == 1_500_000
      assert job.shipping_fee_currency == "IDR"
    end

    test "normalizes blank delivery context fields and missing fee currency to nil" do
      payable_driver()
      number = order_number()

      res =
        CourierTelemetryServer.dispatch_courier(
          %DispatchCourierRequest{
            merchant_principal_id: @merchant,
            customer_principal_id: "   ",
            order_number: number,
            pickup_point: %GeoPoint{latitude: elem(@pickup, 0), longitude: elem(@pickup, 1)},
            delivery_point: %GeoPoint{latitude: -6.2088, longitude: 106.8456},
            pickup_address_text: "   ",
            delivery_address_text: "",
            merchant_store_name: " ",
            recipient_name: "",
            shipping_service_tier: "  ",
            shipping_fee: %Money{amount_minor: 500, currency: " "}
          },
          nil
        )

      assert res.success == true

      job = Repo.get_by!(Order, order_number: number)
      assert job.customer_principal_id == nil
      assert job.pickup_address == nil
      assert job.dropoff_address == nil
      assert job.merchant_store_name == nil
      assert job.recipient_name == nil
      assert job.shipping_service_tier == nil
      assert job.shipping_fee_minor == nil
      assert job.shipping_fee_currency == nil
    end
  end

  describe "a dispatch that fails" do
    test "refuses when no driver is available, rather than naming an offline one" do
      _idle = driver_fixture()

      res = dispatch(order_number())

      assert res.success == false
      assert res.error.error_code == "NO_DRIVER_AVAILABLE"
      assert res.assigned_driver_name == ""
      assert res.dispatch_ref == ""
    end

    test "refuses a dispatch that does not name an order" do
      payable_driver()

      res = dispatch("   ")

      assert res.success == false
      assert res.error.error_code == "BLANK_ORDER_NUMBER"
      assert Repo.aggregate(Order, :count) == 0
    end

    test "refuses when no delivery point was given, rather than dispatching blind" do
      payable_driver()

      res = dispatch_without_point(order_number(), :delivery)

      assert res.success == false
      assert res.error.error_code == "NO_POINT"
      assert Repo.aggregate(Order, :count) == 0
    end

    test "refuses when no pickup point was given" do
      payable_driver()

      res = dispatch_without_point(order_number(), :pickup)

      assert res.success == false
      assert res.error.error_code == "NO_POINT"
      assert Repo.aggregate(Order, :count) == 0
    end

    test "treats 0,0 as absent, because it is a real place in the Atlantic" do
      payable_driver()

      res =
        CourierTelemetryServer.dispatch_courier(
          %DispatchCourierRequest{
            merchant_principal_id: @merchant,
            order_number: order_number(),
            pickup_point: %GeoPoint{latitude: 0.0, longitude: 0.0},
            delivery_point: %GeoPoint{latitude: -6.2088, longitude: 106.8456}
          },
          nil
        )

      assert res.success == false
      assert res.error.error_code == "NO_POINT"
    end

    test "refuses an assignment to a driver whose identity standing is revoked" do
      {driver, principal} = payable_driver()
      _ = registered_driver_fixture(principal, %{vehicle_plate: driver.vehicle_plate})

      res = dispatch(order_number())

      assert res.success == false
      assert res.error.error_code == "DRIVER_NOT_PAYABLE"
      assert res.assigned_driver_principal_id == ""
    end

    test "refuses a job that has already been delivered" do
      {driver, _principal} = payable_driver()
      number = order_number()
      assert dispatch(number).success == true

      order = Repo.get_by(Order, order_number: number)
      {:ok, _} = Dispatch.mark_picked_up(order.id, driver.id)
      {:ok, _} = Dispatch.mark_delivered(order.id, driver.id, proof_for(order.id))

      res = dispatch(number)

      assert res.success == false
      assert res.error.error_code == "ORDER_ALREADY_FINISHED"
    end
  end

  describe "the parcel's weight" do
    defp dispatch_weighing(number, grams) do
      CourierTelemetryServer.dispatch_courier(
        %DispatchCourierRequest{
          merchant_principal_id: @merchant,
          order_number: number,
          pickup_point: %GeoPoint{latitude: elem(@pickup, 0), longitude: elem(@pickup, 1)},
          delivery_point: %GeoPoint{latitude: -6.2088, longitude: 106.8456},
          parcel_weight_grams: grams
        },
        nil
      )
    end

    test "is booked in whole kilograms, rounded up" do
      payable_driver()
      number = order_number()

      assert dispatch_weighing(number, 4_100).success == true
      assert Repo.get_by(Order, order_number: number).weight_kg == 5
    end

    test "is refused when negative, and nothing is booked" do
      number = order_number()

      res = dispatch_weighing(number, -500)

      assert res.success == false
      assert res.error.error_code == "INVALID_PARCEL_WEIGHT"
      assert Repo.get_by(Order, order_number: number) == nil
    end
  end

  test "a dispatch the fleet cannot answer is an error status, which order retries, never a refusal" do
    Sandbox.mode(Repo, :manual)

    request = %DispatchCourierRequest{
      merchant_principal_id: @merchant,
      order_number: order_number(),
      pickup_point: %GeoPoint{latitude: elem(@pickup, 0), longitude: elem(@pickup, 1)},
      delivery_point: %GeoPoint{latitude: -6.2088, longitude: 106.8456}
    }

    assert_raise DBConnection.OwnershipError, fn ->
      CourierTelemetryServer.dispatch_courier(request, nil)
    end
  end

  describe "get_dispatch_shadow_snapshot/2" do
    test "returns anonymized active orders and online couriers with 3-decimal coordinates and zero PII" do
      {driver_a, _principal_a} = payable_driver()
      {driver_b, _principal_b} = payable_driver()
      {driver_c, _principal_c} = payable_driver()

      :ok =
        Tracking.track_location(
          driver_a.id,
          telemetry_attrs(%{latitude: -6.175489, longitude: 106.827291})
        )

      :ok =
        Tracking.track_location(
          driver_b.id,
          telemetry_attrs(%{latitude: -6.208844, longitude: 106.845612})
        )

      :ok =
        Tracking.track_location(
          driver_c.id,
          telemetry_attrs(%{latitude: -6.221912, longitude: 106.851188})
        )

      {:ok, _} = Tracking.fetch_state(driver_a.id)
      {:ok, _} = Tracking.fetch_state(driver_b.id)
      {:ok, _} = Tracking.fetch_state(driver_c.id)

      order_num = "ORD-SHADOW-SECRET-1"

      assert CourierTelemetryServer.dispatch_courier(
               %DispatchCourierRequest{
                 merchant_principal_id: @merchant,
                 order_number: order_num,
                 pickup_point: %GeoPoint{latitude: elem(@pickup, 0), longitude: elem(@pickup, 1)},
                 delivery_point: %GeoPoint{latitude: -6.2088, longitude: 106.8456},
                 pickup_address_text: "Secret Pickup Lane 99",
                 delivery_address_text: "Secret Dropoff Road 42",
                 merchant_store_name: "Hidden Store",
                 recipient_name: "Private Recipient"
               },
               nil
             ).success == true

      res =
        CourierTelemetryServer.get_dispatch_shadow_snapshot(
          %GetDispatchShadowSnapshotRequest{max_orders: 3, max_couriers: 3},
          nil
        )

      assert res.total_pending_orders == 1
      assert res.total_online_couriers == 2
      assert length(res.orders) == 1
      assert length(res.couriers) == 2
      assert res.captured_at.seconds > 0

      [order] = res.orders
      assert order.order_index == 0
      assert order.pickup_lat == -6.175
      assert order.pickup_lon == 106.827

      assert Enum.map(res.couriers, & &1.courier_index) == [0, 1]

      wire = GetDispatchShadowSnapshotResponse.encode(res)
      refute String.contains?(wire, order_num)
      refute String.contains?(wire, @merchant)
      refute String.contains?(wire, driver_a.id)
      refute String.contains?(wire, driver_b.id)
      refute String.contains?(wire, driver_a.vehicle_plate)
      refute String.contains?(wire, "Secret Pickup Lane")
      refute String.contains?(wire, "Secret Dropoff Road")
      refute String.contains?(wire, "Hidden Store")
      refute String.contains?(wire, "Private Recipient")
    end

    test "clamps request bounds and returns empty lists when no live data exists" do
      res =
        CourierTelemetryServer.get_dispatch_shadow_snapshot(
          %GetDispatchShadowSnapshotRequest{max_orders: 0, max_couriers: 99},
          nil
        )

      assert res.total_pending_orders == 0
      assert res.total_online_couriers == 0
      assert res.orders == []
      assert res.couriers == []
    end
  end

  describe "get_dispatch_call_context/2" do
    test "returns found false for blank or unknown order numbers" do
      blank =
        CourierTelemetryServer.get_dispatch_call_context(
          %GetDispatchCallContextRequest{order_number: "   "},
          nil
        )

      missing =
        CourierTelemetryServer.get_dispatch_call_context(
          %GetDispatchCallContextRequest{order_number: "ORD-NO-SUCH-DELIVERY"},
          nil
        )

      assert blank.found == false
      assert missing.found == false
    end

    test "returns assigned courier, merchant, and status for active and delivered dispatches" do
      {driver, principal} = payable_driver()
      number = order_number()
      assert dispatch(number).success == true

      assigned =
        CourierTelemetryServer.get_dispatch_call_context(
          %GetDispatchCallContextRequest{order_number: number},
          nil
        )

      assert assigned.found == true
      assert assigned.order_number == number
      assert assigned.status == :DISPATCH_CALL_STATUS_ASSIGNED
      assert assigned.courier_principal_id == principal
      assert assigned.merchant_principal_id == @merchant
      assert assigned.delivered_at == nil

      order = Repo.get_by!(Order, order_number: number)
      {:ok, _} = Dispatch.mark_picked_up(order.id, driver.id)
      {:ok, _} = Dispatch.mark_delivered(order.id, driver.id, proof_for(order.id))

      delivered =
        CourierTelemetryServer.get_dispatch_call_context(
          %GetDispatchCallContextRequest{order_number: number},
          nil
        )

      assert delivered.found == true
      assert delivered.status == :DISPATCH_CALL_STATUS_DELIVERED
      assert delivered.courier_principal_id == principal
      assert delivered.delivered_at.seconds > 0
    end
  end
end
